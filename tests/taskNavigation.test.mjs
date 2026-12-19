import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'
import {
  createTaskDetailPath,
  getTaskIdFromSearch,
} from '../src/lib/taskNavigation.ts'

const projectId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const taskId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'

test('task detail paths are project-scoped and reject malformed identifiers', () => {
  assert.equal(
    createTaskDetailPath(projectId, taskId),
    `/app/projects/${projectId}?task=${taskId}`,
  )
  assert.equal(createTaskDetailPath('/app/tasks', taskId), null)
  assert.equal(createTaskDetailPath(projectId, 'task/other'), null)
})

test('task query accepts exactly one valid UUID', () => {
  assert.equal(getTaskIdFromSearch(`?task=${taskId}`), taskId)
  assert.equal(getTaskIdFromSearch('?task=not-a-task'), null)
  assert.equal(getTaskIdFromSearch(`?task=${taskId}&task=${projectId}`), null)
})

test('dashboard, calendar and search navigate to the selected task detail', async () => {
  const [dashboard, calendar, shell, projects, drawer] = await Promise.all([
    readFile(new URL('../src/pages/DashboardPage.tsx', import.meta.url), 'utf8'),
    readFile(new URL('../src/pages/CalendarPage.tsx', import.meta.url), 'utf8'),
    readFile(new URL('../src/components/AppShell.tsx', import.meta.url), 'utf8'),
    readFile(new URL('../src/pages/ProjectsPage.tsx', import.meta.url), 'utf8'),
    readFile(new URL('../src/pages/TaskDetailDrawer.tsx', import.meta.url), 'utf8'),
  ])

  assert.match(dashboard, /createTaskDetailPath\(task\.project_id, task\.id\)/)
  assert.match(calendar, /createTaskDetailPath\(task\.project_id, task\.id\)/)
  assert.match(shell, /createTaskDetailPath\(task\.project_id, task\.id\)/)
  assert.match(projects, /getTaskIdFromSearch\(location\.search\)/)
  assert.match(projects, /onClose=\{closeTask\}/)
  assert.match(drawer, /\.eq\('project_id', projectId\)/)
  assert.match(drawer, /task\?\.assignee_user_id === session\?\.user\.id/)
})
