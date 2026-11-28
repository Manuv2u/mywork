# MyWork: plan · track · focus · achieve

My personal work operating system for macOS. It covers calendar, daily planning, tasks, goals, projects, a work journal, productivity insights and an assistant. It also includes an **AWS Cost Manager** module covering Kubernetes, AWS, Azure and GCP.

## Modules
| Module | What it does |
|---|---|
| **My Day** (landing page) | Today's meetings and timeline. Quick add, e.g. `Work on AWS EC2 cost optimization for 2 hours at 3pm #ec2 !high due fri`. Shows working, meeting, focus, planned and remaining time; warns when the calendar is full; suggests which open tasks fit the free slots; carries unfinished work forward |
| **Dashboard** | Today at a glance, up-next list, meetings vs focus this week, goals and project progress, cost summary |
| **My Calendar** | Day, week, month and agenda views. Colour-coded meetings, team meetings, focus, planned work, personal events, deadlines and milestones. Recurring events, reminders, attendees, notes, priority, and links to projects/goals/tasks. Double-click to create |
| **My Tasks** | List, Kanban (drag and drop) and calendar views. Statuses: Backlog, Planned, In Progress, Blocked, Completed, Cancelled. Filters, search, dependencies, estimated vs actual effort, overdue highlighting |
| **My Goals** | Daily to long-term goals with milestones. Progress comes from linked tasks (effort-weighted), never inflated, and shows an "expected by now" marker |
| **Projects** | Tasks, milestones, progress, remaining effort, linked calendar activity |
| **Team Calendar** | Read-only meetings from Mac calendars (EventKit: Google Workspace, Microsoft 365, iCloud) and Google Calendar (OAuth 2.0 + PKCE, `calendar.readonly`, incremental sync, de-duplicated by provider event id) |
| **Work Journal** | Accomplishments, work in progress, blockers, decisions, notes, tomorrow's plan. "Draft from today's data" fills only empty sections from stored data, and nothing is saved until you review it |
| **Productivity Insights** | Daily completion, weekly trend, when meetings happen, planned vs actual effort, goal progress, late-hours warnings |
| **Assistant** | Deterministic answers built only from your data, e.g. "focus today", overdue, blocked, "before next meeting", focus time tomorrow, carry forward. Any change it suggests needs confirmation |
| **AWS Cost Manager** | Everything from before. Each recommendation now has **Create task**, which you can link to a project/goal and schedule |

The timezone defaults to Asia/Kolkata (changeable in Settings). Working hours, breaks, working days and reminders are configurable too.

## Infrastructure Cost Manager

Covers Kubernetes, AWS, Azure and GCP infrastructure and what it costs.
It's a single native SwiftUI app, with no backend, frontend, server or network port.
It reads data straight from this Mac using the logins already on it. It's **read-only** and runs only on this machine.

## Privacy & security
- Runs only on this Mac. There's no server, and the only network port is a 127.0.0.1 listener that exists during Google sign-in.
- Requires Touch ID or your Mac password to open, and locks again when the screen locks or sleeps.
- Work data is in `~/Library/Application Support/MyWork/work.sqlite` (file mode 600). Every row has a `user_id`, and an audit log records changes.
- OAuth tokens and client secrets are kept in the macOS Keychain.
- External calendars are never modified.

## Tests
```bash
.build/release/MyWork --worktest   # planner, quick-add, availability, recurrence, progress, DB uniqueness and isolation
.build/release/MyWork --selftest   # read-only policy + live infrastructure collectors
```

## Install / update
```bash
./scripts/install.sh --open      # builds, signs ad-hoc, installs /Applications/MyWork.app, launches it
```
Needs macOS 14 or later and the Xcode Command Line Tools (`swift`).

## How it reads data
| Source | Uses | Notes |
|---|---|---|
| Kubernetes | `kubectl` + `~/.kube/config` (EKS `aws`, AKS `kubelogin`, GKE `gke-gcloud-auth-plugin`) | Live usage comes from metrics-server, or from the kubelet Summary API when metrics-server isn't installed |
| AWS | `aws` CLI profiles / SSO | Inventory, CloudWatch CPU, Price List, Spot prices, Cost Explorer |
| Azure | `az login` | Inventory, Retail Prices API (public), Cost Management query |
| GCP | `gcloud` login | Inventory, Cloud Billing Catalog prices. Actual GCP spend needs a BigQuery billing export, so it isn't shown |

Every command goes through `ReadOnlyPolicy` (`Sources/MyWork/Core/Shell.swift`).
- **Allowed:** get, list, describe and show verbs.
- **Blocked:** delete, scale, update, put, `get-credentials`, and anything that reads keys or secrets.
- The only POST allowed is Azure's read-only Cost Management *query*.

To test it: `/Applications/MyWork.app/Contents/MacOS/MyWork --selftest` checks the policy and every collector, without opening the UI.

## Where data lives
`~/Library/Application Support/MyWork/` holds:
- a price and billing cache (prices kept 7 days, billing 12 hours)
- `history.sqlite`, the usage samples taken every 5 minutes and kept 14 days

No credentials are ever stored.

## Cost model
- **Node price** is the On-Demand list price, or the current Spot price for Spot nodes. It's split into $/vCPU-hour and $/GiB-hour using OpenCost's CPU:RAM weighting.
- **Each container** is charged max(request, live usage). The rest of each node's cost is shown as system-reserved or idle.
- **PVC disks** are priced by size and storage class.
- Every number is labelled **ESTIMATE**, **BILLED**, **LIVE**, **HISTORY** or **FORECAST**.
