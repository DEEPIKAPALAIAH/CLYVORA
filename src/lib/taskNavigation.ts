const uuidPattern =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i

export function createTaskDetailPath(projectId: string, taskId: string) {
  if (!uuidPattern.test(projectId) || !uuidPattern.test(taskId)) return null
  return `/app/projects/${projectId}?task=${encodeURIComponent(taskId)}`
}

export function getTaskIdFromSearch(search: string) {
  const values = new URLSearchParams(search).getAll('task')
  if (values.length !== 1 || !uuidPattern.test(values[0])) return null
  return values[0]
}
