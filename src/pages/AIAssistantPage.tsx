import { useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { Check, FileImage, FileText, Sparkles, Upload, X } from 'lucide-react'
import { z } from 'zod'
import { useAuth } from '../auth/useAuth'
import { useOrganizationAccess } from '../auth/useOrganizationAccess'
import {
  aiFunctionErrorMessage,
  displayAIErrorMessage,
} from '../lib/aiFunctionErrors'
import { supabase } from '../lib/supabase'

const allowedTypes = new Set([
  'image/jpeg',
  'image/png',
  'image/webp',
  'application/pdf',
  'text/plain',
  'text/csv',
])
const taskSchema = z.object({
  title: z.string().min(1).max(240),
  description: z.string().max(4000),
  priority: z.enum(['low', 'normal', 'high', 'urgent']),
})
const resultSchema = z.object({
  summary: z.string().max(2000),
  answer: z.string().max(12000),
  tasks: z.array(taskSchema).max(30),
  milestones: z.array(z.object({
    title: z.string().max(240),
    description: z.string().max(2000),
    date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).nullable(),
  })).max(20),
  workflows: z.array(z.object({
    title: z.string().min(1).max(240),
    description: z.string().max(2000),
    steps: z.array(z.string().max(500)).max(20),
  })).max(20),
  design_recommendations: z.array(z.object({
    title: z.string().max(240),
    description: z.string().max(3000),
    category: z.string().max(80),
  })).max(20),
})
const projectSchema = z.object({ id: z.string().uuid(), name: z.string() })
const createJobResponseSchema = z.object({
  job_id: z.string().uuid(),
  reused: z.boolean(),
  status: z.enum(['uploading', 'uploaded', 'processing', 'proposed', 'failed', 'applied', 'rejected']),
  files: z.array(z.object({
    file_id: z.string().uuid(),
    file_name: z.string(),
    mime_type: z.string(),
    file_size: z.number().int(),
    storage_path: z.string(),
    uploaded: z.boolean(),
  })),
})
const pendingSubmissionSchema = z.object({
  scopeKey: z.string(),
  fingerprint: z.string().regex(/^[0-9a-f]{64}$/),
  key: z.string().uuid(),
  projectId: z.string().uuid(),
  intent: z.enum(['project_extraction', 'image_qa', 'design_review']),
  question: z.string().min(1).max(4000),
  files: z.array(z.object({
    name: z.string(),
    mimeType: z.string(),
    size: z.number().int(),
    sha256: z.string().regex(/^[0-9a-f]{64}$/),
  })).min(1).max(5),
})
const jobSchema = z.object({
  id: z.string().uuid(),
  intent: z.enum(['project_extraction', 'image_qa', 'design_review']),
  question: z.string(),
  status: z.enum(['uploading', 'uploaded', 'processing', 'proposed', 'failed', 'applied', 'rejected']),
  result: resultSchema.nullable(),
  failure_code: z.string().nullable(),
  created_at: z.string(),
})
type AIJob = z.infer<typeof jobSchema>
type AIResult = z.infer<typeof resultSchema>
type AIFormState = {
  scopeKey: string | null
  projectId: string
  intent: AIJob['intent']
  question: string
  files: File[]
  pending: z.infer<typeof pendingSubmissionSchema> | null
}

function messageFrom(error: unknown) {
  return error instanceof Error ? error.message : 'The AI request could not be completed.'
}

function compareText(left: string, right: string) {
  return left < right ? -1 : left > right ? 1 : 0
}

async function sha256(value: string | Uint8Array) {
  const input = typeof value === 'string' ? new TextEncoder().encode(value) : value
  const bytes = new ArrayBuffer(input.byteLength)
  new Uint8Array(bytes).set(input)
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return Array.from(new Uint8Array(digest), (byte) =>
    byte.toString(16).padStart(2, '0'),
  ).join('')
}

async function fingerprintSubmission(input: {
  organizationId: string
  projectId: string
  intent: AIJob['intent']
  question: string
  files: File[]
}) {
  const hashedFiles = await Promise.all(input.files.map(async (file) => ({
    name: file.name,
    mimeType: file.type,
    size: file.size,
    sha256: await sha256(new Uint8Array(await file.arrayBuffer())),
  })))
  hashedFiles.sort((left, right) =>
    compareText(left.name, right.name)
    || compareText(left.mimeType, right.mimeType)
    || left.size - right.size
    || compareText(left.sha256, right.sha256),
  )
  const fingerprint = await sha256(JSON.stringify({
    organizationId: input.organizationId,
    projectId: input.projectId,
    intent: input.intent,
    question: input.question,
    files: hashedFiles,
  }))
  return { fingerprint, files: hashedFiles }
}

function readPendingSubmission(scopeKey: string) {
  try {
    const storageKey = `clyvora:ai-submission:${scopeKey}`
    const value = sessionStorage.getItem(storageKey)
    if (!value) return null
    const parsed: unknown = JSON.parse(value)
    const result = pendingSubmissionSchema.safeParse(parsed)
    if (result.success && result.data.scopeKey === scopeKey) return result.data
    sessionStorage.removeItem(storageKey)
  } catch {
    return null
  }
  return null
}

function storePendingSubmission(
  scopeKey: string,
  submission: z.infer<typeof pendingSubmissionSchema>,
) {
  sessionStorage.setItem(
    `clyvora:ai-submission:${scopeKey}`,
    JSON.stringify(submission),
  )
}

function clearPendingSubmission(scopeKey: string) {
  sessionStorage.removeItem(`clyvora:ai-submission:${scopeKey}`)
}

function formStateForScope(scopeKey: string | null): AIFormState {
  const pending = scopeKey ? readPendingSubmission(scopeKey) : null
  return {
    scopeKey,
    projectId: pending?.projectId ?? '',
    intent: pending?.intent ?? 'project_extraction',
    question: pending?.question ?? '',
    files: [],
    pending,
  }
}

function intentName(intent: AIJob['intent']) {
  const labels = {
    project_extraction: 'Project extraction',
    image_qa: 'Image and document Q&A',
    design_review: 'Design intelligence',
  }
  return labels[intent]
}

type AIWorkspaceData = {
  projects: z.infer<typeof projectSchema>[]
  jobs: AIJob[]
}

async function fetchAIWorkspace(
  organizationId: string,
  userId: string,
): Promise<AIWorkspaceData> {
  const [projectResult, jobResult] = await Promise.all([
    supabase.from('projects').select('id, name').eq('organization_id', organizationId)
      .order('name').limit(500),
    supabase.from('ai_jobs')
      .select('id, intent, question, status, result, failure_code, created_at')
      .eq('organization_id', organizationId).eq('created_by', userId)
      .order('created_at', { ascending: false }).limit(50),
  ])
  if (projectResult.error) throw projectResult.error
  if (jobResult.error) throw jobResult.error
  const parsedProjects = z.array(projectSchema).safeParse(projectResult.data ?? [])
  const parsedJobs = z.array(jobSchema).safeParse(jobResult.data ?? [])
  if (!parsedProjects.success || !parsedJobs.success) {
    throw new Error('AI workspace data failed validation.')
  }
  return { projects: parsedProjects.data, jobs: parsedJobs.data }
}

export default function AIAssistantPage() {
  const { selectedOrganization } = useOrganizationAccess()
  const { session } = useAuth()
  const organizationId = selectedOrganization?.id
  const userId = session?.user.id
  const scopeKey = organizationId && userId ? `${organizationId}:${userId}` : null
  const [formState, setFormState] = useState<AIFormState>(() =>
    formStateForScope(scopeKey),
  )
  const currentForm = useMemo(
    () => formState.scopeKey === scopeKey
      ? formState
      : formStateForScope(scopeKey),
    [formState, scopeKey],
  )
  const { projectId, intent, question, files } = currentForm
  const [projects, setProjects] = useState<z.infer<typeof projectSchema>[]>([])
  const [jobs, setJobs] = useState<AIJob[]>([])
  const [results, setResults] = useState<Record<string, AIResult>>({})
  const [loadedScope, setLoadedScope] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const submitLockRef = useRef(false)
  const [scopedError, setScopedError] = useState<{
    scopeKey: string | null
    message: string | null
  } | null>(null)
  const loading = Boolean(organizationId) && (
    !userId || loadedScope !== scopeKey
  )
  const error = scopedError?.scopeKey === scopeKey ? scopedError.message : null
  const [notice, setNotice] = useState<string | null>(
    null,
  )

  function updateFormState(patch: Partial<Omit<AIFormState, 'scopeKey'>>) {
    setFormState((current) => ({
      ...(current.scopeKey === scopeKey ? current : currentForm),
      ...patch,
      scopeKey,
    }))
  }

  function setError(message: string | null) {
    setScopedError({ scopeKey, message })
  }

  function applyWorkspaceData(workspace: AIWorkspaceData) {
    setProjects(workspace.projects)
    setFormState((current) => {
      const base = current.scopeKey === scopeKey ? current : currentForm
      return {
        ...base,
        scopeKey,
        projectId: base.projectId
          && workspace.projects.some((project) => project.id === base.projectId)
          ? base.projectId
          : workspace.projects[0]?.id ?? '',
      }
    })
    setJobs(workspace.jobs)
    setResults(Object.fromEntries(workspace.jobs.flatMap((job): [string, AIResult][] =>
      job.result ? [[job.id, job.result]] : [],
    )))
    setError(null)
  }

  useEffect(() => {
    if (!organizationId || !userId) return
    let active = true
    const requestScope = `${organizationId}:${userId}`
    void (async () => {
      try {
        const workspace = await fetchAIWorkspace(organizationId, userId)
        if (!active) return
        applyWorkspaceData(workspace)
        setScopedError({ scopeKey: requestScope, message: null })
      } catch (loadError: unknown) {
        if (active) {
          setProjects([])
          updateFormState({ projectId: '' })
          setJobs([])
          setResults({})
          setScopedError({
            scopeKey: requestScope,
            message: messageFrom(loadError),
          })
        }
      } finally {
        if (active) setLoadedScope(requestScope)
      }
    })()
    return () => { active = false }
  }, [organizationId, userId])

  const totalFileSize = useMemo(
    () => files.reduce((total, file) => total + file.size, 0),
    [files],
  )

  function chooseFiles(selectedFiles: FileList | null) {
    const next = Array.from(selectedFiles ?? [])
    const issue = next.length > 5
      ? 'Choose no more than five files.'
      : next.some((file) => !allowedTypes.has(file.type))
        ? 'Allowed types are JPEG, PNG, WebP, PDF, plain text and CSV.'
        : next.some((file) => file.size < 1 || file.size > 10485760)
          ? 'Each file must be no larger than 10 MiB.'
          : next.reduce((total, file) => total + file.size, 0) > 26214400
            ? 'The combined file size must not exceed 25 MiB.'
            : null
    setError(issue)
    updateFormState({ files: issue ? [] : next })
  }

  async function processJob(jobId: string) {
    const { data, error: invokeError } = await supabase.functions.invoke('ai-assistant', {
      body: { job_id: jobId },
    })
    if (invokeError) {
      throw new Error(await aiFunctionErrorMessage(invokeError))
    }
    const parsed = resultSchema.safeParse(isRecord(data) ? data.result : null)
    if (!parsed.success) throw new Error('The saved AI proposal failed validation.')
    setResults((current) => ({ ...current, [jobId]: parsed.data }))
    if (organizationId && userId) {
      applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
    }
  }

  async function submitRequest(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!organizationId || !projectId) {
      setError('Choose a project you can access.')
      return
    }
    if (!files.length) {
      setError('Upload at least one image or document.')
      return
    }
    if (totalFileSize > 26214400) {
      setError('The combined file size must not exceed 25 MiB.')
      return
    }
    if (submitLockRef.current) return
    submitLockRef.current = true
    setSubmitting(true)
    setError(null)
    setNotice(null)
    let jobId: string | null = null
    try {
      if (!scopeKey) throw new Error('Your authenticated organization scope is unavailable.')
      const { fingerprint, files: fileFingerprints } = await fingerprintSubmission({
        organizationId,
        projectId,
        intent,
        question: question.trim(),
        files,
      })
      const savedSubmission = readPendingSubmission(scopeKey) ?? currentForm.pending
      const submission = savedSubmission?.fingerprint === fingerprint
        ? savedSubmission
        : {
          scopeKey,
          fingerprint,
          key: crypto.randomUUID(),
          projectId,
          intent,
          question: question.trim(),
          files: fileFingerprints,
        }
      storePendingSubmission(scopeKey, submission)
      updateFormState({ pending: submission })

      const { data: createdData, error: createError } = await supabase.rpc('create_ai_job_idempotent', {
        p_organization_id: organizationId,
        p_project_id: projectId,
        p_intent: intent,
        p_question: question.trim(),
        p_submission_key: submission.key,
        p_submission_fingerprint: fingerprint,
      })
      if (createError) throw createError
      const parsedCreation = createJobResponseSchema.safeParse(createdData)
      if (!parsedCreation.success) throw new Error('The AI request was not created.')
      jobId = parsedCreation.data.job_id

      if (parsedCreation.data.reused) {
        const filesMatch = parsedCreation.data.files.every((registered) =>
          files.some((file) =>
            file.name === registered.file_name
            && file.type === registered.mime_type
            && file.size === registered.file_size
          ),
        )
        if (!filesMatch) {
          throw new Error('The saved submission does not match the selected files.')
        }
        if (parsedCreation.data.status === 'uploaded') {
          setNotice('This request was already uploaded. Resuming its processing without creating a duplicate.')
          await processJob(jobId)
          setNotice('Proposal ready. Review it before applying any changes.')
          clearPendingSubmission(scopeKey)
          updateFormState({ pending: null })
          return
        } else if (parsedCreation.data.status === 'failed') {
          clearPendingSubmission(scopeKey)
          updateFormState({ pending: null })
          setError('The previous attempt failed. Submit again to create a new attempt; usage limits still apply.')
        } else if (parsedCreation.data.status === 'processing') {
          if (userId) applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
          setNotice('This request is already processing. Its provider request will not be repeated.')
        } else if (parsedCreation.data.status !== 'uploading') {
          if (userId) applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
          setNotice('This request already has a saved result or decision.')
          clearPendingSubmission(scopeKey)
          updateFormState({ pending: null })
        }
      }

      if (parsedCreation.data.status === 'uploading') {
        const usedFileIds = new Set<string>()
        for (const registered of parsedCreation.data.files) {
          if (!files.some((file) =>
            file.name === registered.file_name
            && file.type === registered.mime_type
            && file.size === registered.file_size
          )) {
            throw new Error('The unfinished submission contains a different file manifest.')
          }
        }
        for (const file of files) {
          const registered = parsedCreation.data.files.find((slot) =>
            !usedFileIds.has(slot.file_id)
            && file.name === slot.file_name
            && file.type === slot.mime_type
            && file.size === slot.file_size
          )
          if (registered) usedFileIds.add(registered.file_id)
          if (registered?.uploaded) continue
          let path = registered?.storage_path
          if (!path) {
            const { data: registeredData, error: registerError } = await supabase.rpc('register_ai_job_file', {
              p_job_id: jobId,
              p_file_name: file.name,
              p_mime_type: file.type,
              p_file_size: file.size,
            })
            if (registerError) throw registerError
            const record = Array.isArray(registeredData) ? registeredData[0] : null
            if (!isRecord(record) || typeof record.storage_path !== 'string') {
              throw new Error('The uploaded file could not be registered.')
            }
            path = record.storage_path
          }
          const { error: uploadError } = await supabase.storage
            .from('ai-inputs')
            .upload(path, file, { contentType: file.type, upsert: Boolean(registered) })
          if (uploadError) throw uploadError
        }

        const { error: finalizeError } = await supabase.rpc('finalize_ai_job_upload', {
          p_job_id: jobId,
        })
        if (finalizeError) throw finalizeError
        setNotice('Files uploaded privately. Processing the proposal…')
      }

      if (parsedCreation.data.status === 'processing') return
      if (parsedCreation.data.status !== 'uploading'
        && parsedCreation.data.status !== 'uploaded') return
      await processJob(jobId)
      setNotice('Proposal ready. Review it before applying any changes.')
      updateFormState({ files: [], question: '', pending: null })
      clearPendingSubmission(scopeKey)
    } catch (requestError: unknown) {
      if (jobId && organizationId && userId) {
        try {
          applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
        } catch (reloadError: unknown) {
          setError(`${messageFrom(requestError)} ${messageFrom(reloadError)}`)
        }
      }
      setError(displayAIErrorMessage(requestError))
    } finally {
      submitLockRef.current = false
      setSubmitting(false)
    }
  }

  function updateTask(jobId: string, index: number, patch: Partial<AIResult['tasks'][number]>) {
    setResults((current) => {
      const result = current[jobId]
      if (!result) return current
      return {
        ...current,
        [jobId]: {
          ...result,
          tasks: result.tasks.map((task, taskIndex) =>
            taskIndex === index ? { ...task, ...patch } : task),
        },
      }
    })
  }

  async function saveTaskEdits(jobId: string) {
    const result = results[jobId]
    if (!result) return false
    const parsed = z.array(taskSchema).safeParse(result.tasks)
    if (!parsed.success) {
      setError('Review task titles, descriptions and priorities before saving the proposal.')
      return false
    }
    const { error: saveError } = await supabase.rpc('revise_ai_task_proposal', {
      p_job_id: jobId,
      p_tasks: parsed.data,
    })
    if (saveError) {
      setError(messageFrom(saveError))
      return false
    }
    else {
      setError(null)
      setNotice('Your editable task proposal has been saved.')
      return true
    }
  }

  async function applyProposal(jobId: string) {
    if (!window.confirm('Create these tasks in the selected project? This will make real changes.')) return
    if (!await saveTaskEdits(jobId)) return
    const { data, error: applyError } = await supabase.rpc('apply_ai_task_proposal', {
      p_job_id: jobId,
      p_confirmed: true,
    })
    if (applyError) {
      setError(messageFrom(applyError))
      return
    }
    setNotice(`${data} proposed task${data === 1 ? '' : 's'} created.`)
    if (organizationId && userId) {
      applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
    }
  }

  async function rejectProposal(jobId: string) {
    const { error: rejectError } = await supabase.rpc('reject_ai_proposal', { p_job_id: jobId })
    if (rejectError) setError(messageFrom(rejectError))
    else if (organizationId && userId) {
      applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
    }
  }

  if (!organizationId) return <main className="dashboard-content"><p>Select an organization to use AI tools.</p></main>
  if (loading) return <main className="dashboard-content"><p>Loading AI workspace…</p></main>

  return (
    <main className="dashboard-content workforce-page ai-assistant-page">
      <header className="management-header">
        <div>
          <span className="eyebrow">HUMAN-APPROVED AI</span>
          <h1><Sparkles size={25} /> AI workspace</h1>
          <p>Analyze project visuals and documents. AI suggestions are proposals only; nothing changes until you approve it.</p>
        </div>
      </header>
      <div className="ai-privacy-note">
        Uploads are private to you and your selected project, encrypted in Supabase Storage, and retained according to organization settings. When you start analysis, your selected files and question are sent to the configured AI provider (OpenAI). Use work-related content only; uploaded content is treated as untrusted input.
      </div>
      {error && <div className="dashboard-error" role="alert">{error}</div>}
      {(notice || currentForm.pending) && (
        <p className="form-alert success" role="status">
          {notice ?? 'An interrupted submission was restored. Select the same files to resume it safely.'}
        </p>
      )}

      <section className="management-panel workforce-section">
        <h2><Upload size={18} /> Start an analysis</h2>
        {!projects.length ? (
          <p className="workforce-muted">You need access to at least one project before requesting analysis.</p>
        ) : (
          <form className="workforce-form settings-grid" onSubmit={(event) => void submitRequest(event)}>
            <label className="form-field"><span>Project scope</span>
              <select value={projectId} onChange={(event) => updateFormState({ projectId: event.target.value })} required>
                {projects.map((project) => <option value={project.id} key={project.id}>{project.name}</option>)}
              </select>
            </label>
            <label className="form-field"><span>Capability</span>
              <select value={intent} onChange={(event) => updateFormState({ intent: event.target.value as AIJob['intent'] })}>
                <option value="project_extraction">Extract tasks and milestones</option>
                <option value="image_qa">Ask about images and documents</option>
                <option value="design_review">Review UI design and accessibility</option>
              </select>
            </label>
            <label className="form-field workforce-form-wide"><span>Question or instructions</span>
              <textarea value={question} onChange={(event) => updateFormState({ question: event.target.value })} minLength={1} maxLength={4000} required placeholder="What should the assistant focus on?" />
            </label>
            <label className="form-field workforce-form-wide ai-file-picker">
              <span>Images and documents (up to 5 files, 10 MiB each)</span>
              <input type="file" accept="image/jpeg,image/png,image/webp,application/pdf,text/plain,text/csv" multiple onChange={(event) => chooseFiles(event.target.files)} />
            </label>
            {files.length > 0 && (
              <ul className="ai-file-list workforce-form-wide">
                {files.map((file) => (
                  <li key={`${file.name}:${file.size}:${file.lastModified}`}>
                    {file.type.startsWith('image/') ? <FileImage size={16} /> : <FileText size={16} />}
                    <span>{file.name} · {(file.size / 1024 / 1024).toFixed(2)} MiB</span>
                    <button type="button" aria-label={`Remove ${file.name}`} onClick={() => updateFormState({ files: files.filter((entry) => entry !== file) })}><X size={15} /></button>
                  </li>
                ))}
              </ul>
            )}
            <button className="primary-button workforce-form-wide" type="submit" disabled={submitting || !files.length}>
              <Sparkles size={16} /> {submitting ? 'Processing…' : 'Analyze and prepare proposal'}
            </button>
          </form>
        )}
      </section>

      <section className="management-panel workforce-section">
        <div className="workforce-section-heading"><h2>Recent analyses</h2><span>Private to your account</span></div>
        {jobs.length === 0 ? <p className="workforce-muted">No AI analyses yet.</p> : (
          <div className="ai-job-list">
            {jobs.map((job) => {
              const result = results[job.id] ?? job.result
              return (
                <article className="ai-job-card" key={job.id}>
                  <header>
                    <div>
                      <strong>{intentName(job.intent)}</strong>
                      <small>{new Date(job.created_at).toLocaleString()} · {job.status.replace('_', ' ')}</small>
                    </div>
                    {job.status === 'uploaded' && (
                      <button className="button-secondary" type="button" onClick={() => {
                        setError(null)
                        void processJob(job.id).catch(async (processError: unknown) => {
                          const errorMessage = displayAIErrorMessage(processError)
                          let combinedMessage = errorMessage
                          if (organizationId && userId) {
                            try {
                              applyWorkspaceData(await fetchAIWorkspace(organizationId, userId))
                            } catch (reloadError: unknown) {
                              combinedMessage = `${errorMessage} ${messageFrom(reloadError)}`
                            }
                          }
                          setError(combinedMessage)
                        })
                      }}>Retry processing</button>
                    )}
                  </header>
                  <p>{job.question}</p>
                  {job.status === 'failed' && <p className="workforce-muted">Processing failed. You can start a new analysis with the same files.</p>}
                  {result && (
                    <div className="ai-result">
                      <h3>AI summary</h3>
                      <p>{result.summary}</p>
                      {result.answer && <p className="ai-answer">{result.answer}</p>}
                      {result.milestones.length > 0 && (
                        <div>
                          <h3>Milestone suggestions</h3>
                          <ul>{result.milestones.map((milestone, index) => (
                            <li key={`${milestone.title}:${index}`}><strong>{milestone.title}</strong>{milestone.date && ` · ${milestone.date}`} — {milestone.description}</li>
                          ))}</ul>
                        </div>
                      )}
                      {result.workflows.length > 0 && (
                        <div>
                          <h3>Workflow suggestions (not applied)</h3>
                          {result.workflows.map((workflow, index) => (
                            <div className="ai-workflow" key={`${workflow.title}:${index}`}>
                              <strong>{workflow.title}</strong>
                              <p>{workflow.description}</p>
                              <ol>{workflow.steps.map((step, stepIndex) => (
                                <li key={`${stepIndex}:${step}`}>{step}</li>
                              ))}</ol>
                            </div>
                          ))}
                        </div>
                      )}
                      {result.design_recommendations.length > 0 && (
                        <div>
                          <h3>Design recommendations (not applied)</h3>
                          <ul>{result.design_recommendations.map((recommendation, index) => (
                            <li key={`${recommendation.title}:${index}`}><strong>{recommendation.title}</strong> · {recommendation.category} — {recommendation.description}</li>
                          ))}</ul>
                        </div>
                      )}
                      {result.tasks.length > 0 && (
                        <div className="ai-proposed-tasks">
                          <h3>Editable task proposals</h3>
                          {result.tasks.map((task, index) => (
                            <div className="ai-proposed-task" key={`${task.title}:${index}`}>
                              <label className="form-field"><span>Task title</span>
                                <input value={task.title} maxLength={240} onChange={(event) => updateTask(job.id, index, { title: event.target.value })} />
                              </label>
                              <label className="form-field"><span>Description</span>
                                <textarea value={task.description} maxLength={4000} onChange={(event) => updateTask(job.id, index, { description: event.target.value })} />
                              </label>
                              <label className="form-field"><span>Priority</span>
                                <select value={task.priority} onChange={(event) => updateTask(job.id, index, { priority: event.target.value as typeof task.priority })}>
                                  {(['low', 'normal', 'high', 'urgent'] as const).map((priority) => <option key={priority} value={priority}>{priority}</option>)}
                                </select>
                              </label>
                            </div>
                          ))}
                          {job.status === 'proposed' && (
                            <div className="workforce-actions">
                              <button className="button-secondary" type="button" onClick={() => void saveTaskEdits(job.id)}>Save edits</button>
                              <button className="primary-button" type="button" onClick={() => void applyProposal(job.id)}><Check size={15} /> Approve and create tasks</button>
                              <button className="button-secondary" type="button" onClick={() => void rejectProposal(job.id)}>Reject proposal</button>
                            </div>
                          )}
                        </div>
                      )}
                    </div>
                  )}
                  {job.failure_code && <small className="workforce-muted">Error reference: {job.failure_code}</small>}
                </article>
              )
            })}
          </div>
        )}
      </section>
    </main>
  )
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
