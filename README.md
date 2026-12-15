# Expense Tracker Monorepo

Offline-first personal expense tracker with background MongoDB synchronization and a web management console.

## Folder Structure

```
Expense-Tracker/
├── backend/   # Node.js + Express + Mongoose REST & sync API
├── mobile/    # Flutter Android/Desktop offline-first app (SQLite + Sync Outbox)
└── website/   # React + Vite web dashboard backed by MongoDB via backend API
```

## Architecture Overview

1. **Offline-First Mobile (`mobile/`)**:
   - All expenses (single or multiple split entries), incomes, transfers, accounts, categories, settings, and quick floating-bubble entries write immediately to local SQLite (`expense_tracker.db`) for zero-latency offline responsiveness.
   - Local mutations enqueue coalesced operations in `sync_queue` (schema v8).
   - `SyncService` runs quietly in the background (debounced + rate-paced batches + startup/resume + exponential backoff) pushing pending items to `POST /api/sync/batch` and `POST /api/sync/snapshot` without ever blocking local entry.
   - Configure server URL cleanly under **Settings → Cloud Sync → Backend API Server** (defaults to `http://10.0.2.2:5000`).

2. **Node.js Backend (`backend/`)**:
   - Connects to MongoDB Atlas configured in `backend/.env` (`MONGODB_URI`, `MONGODB_DB=expense_tracker`).
   - Exposes idempotent sync endpoints (`/api/sync/batch`, `/api/sync/snapshot`, `/api/sync/status`), analytics (`/api/dashboard`), and REST CRUD for `expenses`, `incomes`, `transfers`, `accounts`, `categories`, and `settings`.
   - Start locally:
     ```bash
     cd backend
     npm install
     npm start
     ```

3. **Web Dashboard (`website/`)**:
   - React + Vite management console reading & managing all records in MongoDB through the backend API.
   - Start locally:
     ```bash
     cd website
     npm install
     npm run dev
     ```
