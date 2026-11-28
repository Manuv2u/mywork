# MyWork: personal work operating system

## 1. Current architecture (before this change)
- A single native SwiftUI macOS app (`Sources/MyWork`), built with SwiftPM and installed by `scripts/install.sh`.
- There's no server, web UI or network port.
- **Infrastructure cost module (kept unchanged):**
  - Collectors for `kubectl`, `aws`, `az` and `gcloud`, all behind `ReadOnlyPolicy`
  - `CostEngine`, `Advisor` and `History` (SQLite usage samples)
  - Views: Overview, Nodes, Workloads, Node Groups, Costs, AWS, Azure, GCP and Recommendations
- **Persistence:** UserDefaults for preferences, a JSON price/billing cache, and `history.sqlite`.
- **Authentication:** none. It's a local single-user app.

## 2. Reused pieces
- Shell / read-only policy, the HTTP helper, `DiskCache` and the formatters (`Fmt`)
- UI components: `Kpi`, `Badge`, `Notice`, `Section2`, `KVList`, `RecCard`
- The navigation shell (`NavigationSplitView`) and `Store`, which stays the cost-manager state
- Recommendations from the cost module now include a **Create task** action

## 3. Module structure
| Module | Files |
|---|---|
| Data layer | `Work/WorkDB.swift`: SQLite with migrations, user-scoped rows and an audit log |
| Domain | `Work/WorkModels.swift`: tasks, goals, projects, milestones, events, journal, connections |
| State | `Work/WorkStore.swift`: CRUD, queries, progress, reminders, app lock |
| Planning | `Work/Planner.swift`: recurrence expansion, availability, quick-add parser, suggestions |
| Calendar sync | `Work/CalendarSync.swift`: EventKit provider, Google Calendar provider (OAuth PKCE + Keychain) and the `CalendarProvider` protocol (Microsoft Graph comes later) |
| Assistant | `Work/Assistant.swift`: deterministic answers built only from stored data; any action asks for confirmation first |
| UI | `Views/Work/*`: Dashboard, My Day, Calendar (day/week/month/agenda), Tasks (list/kanban/calendar), Goals, Projects, Team Calendar, Journal, Insights, Assistant, Settings |

**Navigation:**
- Dashboard
- My Day (the landing page)
- My Calendar
- My Tasks
- My Goals
- Projects
- Team Calendar
- Work Journal
- Productivity Insights
- Assistant
- **AWS Cost Manager** section (all existing pages)
- Settings

## 4. Database (`~/Library/Application Support/MyWork/work.sqlite`)
| Table | Contents |
|---|---|
| `users` | Local user record. Every other table has a `user_id` column |
| `projects`, `goals`, `milestones`, `tasks`, `task_deps` | Linked with foreign-key-style ids (`project_id`, `goal_id`) |
| `events` | Local and external events. `UNIQUE(user_id, source, calendar_id, external_id)` stops sync from creating duplicates; recurrence rules are expanded when queried |
| `calendar_connections` | Provider, account, chosen calendars, sync cursor, last sync time, last error. No tokens; those live in the Keychain |
| `journal` | `UNIQUE(user_id, day)` |
| `day_summaries` | Productivity snapshots |
| `reminder_prefs` | Stored in settings |
| `audit_log` | Every create, update, delete and sync |

Indexes cover the user plus due dates, status, start time and day.

## 5. Calendar integration
1. **Mac calendars (EventKit).** Reads every calendar account configured in macOS Calendar (Google Workspace, Microsoft 365/Exchange, iCloud). It needs a one-time permission prompt and no client id.
2. **Google Calendar API:**
   - Uses OAuth 2.0 for installed apps: PKCE, a one-off loopback redirect on 127.0.0.1 that's open only during sign-in, and the `calendar.readonly` scope.
   - The refresh token is stored in the Keychain.
   - Sync covers a window from 30 days back to 90 days ahead with `singleEvents=true`. After the first full sync it's incremental using `updatedMin`, with `showDeleted` so cancellations are applied.
   - Each event is upserted on the provider's event id.
3. **Microsoft Graph:** implements `CalendarProvider` (planned).

External events are **read-only**. Nothing is ever written to a provider calendar.
The timezone defaults to **Asia/Kolkata** and can be changed in Settings. Events are stored as UTC.

## 6. Roadmap
| Phase | Scope | Status |
|---|---|---|
| 1 | Dashboard, Calendar UI, My Day planner + quick add, Tasks (list/kanban/calendar), Journal | Built |
| 2 | Google OAuth + Mac calendar sync, team meetings, available-time calculation, calendar/task linking | Built |
| 3 | Goals, Projects, Milestones, Insights, Assistant | Built |
| 4 | Cost Manager → tasks/projects/goals/calendar/journal linking | Built |
| Next | Microsoft Graph provider, two-way sync (opt-in), optional LLM summaries (always shown for review first) | — |
