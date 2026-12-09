import { Navigate, Outlet, Route, Routes, useLocation } from 'react-router-dom'
import { useAuth } from './auth/useAuth'
import { AuthenticatedLayout } from './components/AppShell'
import AuthPage from './pages/AuthPage'
import {
  OrganizationOnboardingPage,
  OrganizationSelectPage,
} from './pages/WorkspacePages'
import DashboardPage, { DashboardSectionPage } from './pages/DashboardPage'
import {
  EmployeeDetailsPage,
  EmployeeFormPage,
  EmployeesPage,
} from './pages/EmployeesPage'
import {
  DepartmentDetailsPage,
  DepartmentFormPage,
  DepartmentsPage,
} from './pages/DepartmentsPage'
import {
  ProjectDetailsPage,
  ProjectFormPage,
  ProjectsPage,
} from './pages/ProjectsPage'
import {
  AcceptOrganizationInvitationPage,
  OrganizationInvitationsPage,
} from './pages/OrganizationInvitationsPage'
import './App.css'

function LoadingScreen() {
  return (
    <main className="loading-screen" aria-live="polite">
      <img className="loading-emblem" src="/clyvora-emblem.svg" alt="" />
      <span className="loading-spinner" aria-hidden="true" />
      <p>Restoring your secure session...</p>
    </main>
  )
}

function GuestRoutes() {
  const { isLoading, session } = useAuth()
  if (isLoading) return <LoadingScreen />
  return session ? <Navigate to="/app" replace /> : <Outlet />
}

function ProtectedRoutes() {
  const { isLoading, session } = useAuth()
  const location = useLocation()
  if (isLoading) return <LoadingScreen />
  if (!session) {
    return (
      <Navigate
        to="/login"
        replace
        state={{ from: `${location.pathname}${location.search}${location.hash}` }}
      />
    )
  }
  return <Outlet />
}

function App() {
  return (
    <Routes>
      <Route element={<GuestRoutes />}>
        <Route path="/login" element={<AuthPage mode="login" />} />
        <Route path="/signup" element={<AuthPage mode="signup" />} />
      </Route>
      <Route element={<ProtectedRoutes />}>
        <Route
          path="/accept-invitation"
          element={<AcceptOrganizationInvitationPage />}
        />
        <Route element={<AuthenticatedLayout />}>
          <Route path="/app" element={<DashboardPage />} />
          <Route path="/app/employees" element={<EmployeesPage />} />
          <Route path="/app/employees/new" element={<EmployeeFormPage />} />
          <Route
            path="/app/employees/:employeeId/edit"
            element={<EmployeeFormPage />}
          />
          <Route
            path="/app/employees/:employeeId"
            element={<EmployeeDetailsPage />}
          />
          <Route path="/app/departments" element={<DepartmentsPage />} />
          <Route path="/app/departments/new" element={<DepartmentFormPage />} />
          <Route
            path="/app/departments/:departmentId/edit"
            element={<DepartmentFormPage />}
          />
          <Route
            path="/app/departments/:departmentId"
            element={<DepartmentDetailsPage />}
          />
          <Route path="/app/projects" element={<ProjectsPage />} />
          <Route path="/app/projects/new" element={<ProjectFormPage />} />
          <Route
            path="/app/projects/:projectId/edit"
            element={<ProjectFormPage />}
          />
          <Route
            path="/app/projects/:projectId"
            element={<ProjectDetailsPage />}
          />
          <Route
            path="/app/members"
            element={<OrganizationInvitationsPage />}
          />
          <Route path="/app/:section" element={<DashboardSectionPage />} />
          <Route path="/organizations" element={<OrganizationSelectPage />} />
          <Route path="/onboarding" element={<OrganizationOnboardingPage />} />
        </Route>
      </Route>
      <Route path="/" element={<Navigate to="/app" replace />} />
      <Route path="*" element={<Navigate to="/" replace />} />
    </Routes>
  )
}

export default App
