# Expense Tracker Monorepo

Offline-first personal expense tracker with multi-user background MongoDB synchronization and a Master-protected web analytics & management console.

## Folder Structure

```
Expense-Tracker/
├── backend/   # Node.js + Express + Mongoose REST, Auth & Sync API
├── mobile/    # Flutter Android/Desktop offline-first app (SQLite + Sync Outbox + Onboarding)
└── website/   # React + Vite Admin Console for per-user & platform statistics
```

## Architecture & Authentication Flow

1. **Existing & New Users on Mobile (`mobile/`)**:
   - **Existing Users (App Update)**: Detects existing local SQLite transactions (`expenses`, `incomes`, `transfers`, custom categories/accounts), prompts the user to create an Email & Password, and maps/pushes all existing local data automatically to their personal MongoDB workspace (`userId`) in background batches. Supports offline deferred signup so the user enters the app seamlessly even without network and registers/pushes once online.
   - **New Users**: Sign in or create a new account directly from the Auth screen.
   - **Forgot Password / Reset ID & Password**: Users can verify using the **Master ID** and **Master Password** configured in `backend/.env` (`MASTER_ADMIN_ID`, `MASTER_ADMIN_PASS`) to reset their email or password without losing data.

2. **Node.js Backend (`backend/`)**:
   - Configure `MONGODB_URI`, `MONGODB_DB`, `MASTER_ADMIN_ID`, `MASTER_ADMIN_PASS`, and `AUTH_SECRET` in `backend/.env`.
   - Public endpoints: `GET /api/health`, `POST /api/auth/register`, `POST /api/auth/login`, `POST /api/auth/reset-with-master`, `POST /api/admin/login`.
   - Protected user endpoints isolate data strictly per authenticated user (`userId`), while Master Admin endpoints (`/api/admin/users`, `?workspaceId=...`) allow user-level statistics and management across all users.

3. **Web Admin Console (`website/`)**:
   - Requires Master Admin login (`MASTER_ADMIN_ID` / `MASTER_ADMIN_PASS`).
   - Provides platform-wide statistics, a user directory with per-user metrics, user selection across Overview/Expenses/Accounts/Categories/Settings, and admin credential reset.
