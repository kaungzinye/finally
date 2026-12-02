# Product Interface Specification: Finally for iPhone

## Problem Statement

People need a focused native iPhone interface for reviewing and deciding on the tasks they and their personal agent capture and plan, without adopting a provider's own interface. Provider limitations must not dictate Finally's interaction model, reminders, recurrence behavior, or offline experience.

## Solution

Finally presents one provider-independent task experience backed by a local SwiftData cache. Provider adapters translate the canonical product concepts to their remote systems. Today opens with the Daily Focus, the few things the user will actually do, above everything else scheduled or due today. The domain model, one note per concept with its fields and rules, lives in [`docs/model/`](model/) and is drawn on the Enso Canvas "Finally model". The interface uses Todoist-style inline capture, one-line task rows, chip-based editing, local notifications, recurrence, subtasks, and widgets.

## User Stories

1. As a user, I want to connect a supported task workspace, so that I can use Finally with the task store appropriate to that workspace.
2. As a user, I want Today, Upcoming, and Tasks tabs, with Inbox, projects, an Unscheduled filter, Search, sort, Settings, and a Board view reached from Tasks, so that the daily view stays small and everything else has one home.
3. As a user, I want Today to open with my Daily Focus, headed "3 things to do", and list the rest of Today below it as Other tasks without repeating a pick, so that the day stays small and urgency remains legible.
3a. As a user, I want Today to hold everything scheduled or due today, every overdue task in red, and every missed scheduled day in muted text, so that nothing silently disappears and only missed deadlines look alarming.
4. As a user, I want to create a task inline, so that capture interrupts me as little as possible.
5. As a user, I want natural-language shortcuts for dates, priorities, projects, and labels, so that capture remains fast.
6. As a user, I want selected values displayed as editable chips, so that task structure remains visible without a large form.
7. As a user, I want an optional scheduled day and an optional deadline, so that intention remains distinct from obligation.
7a. As a user, I want capture to read "fri" or "tomorrow" as a scheduled day and "due fri" or "by fri" as a deadline, and to land in Inbox when I name no project, so that I can dump tasks fast.
8. As a user, I want a deadline to support either a date or a specific time, so that the model represents both day-level and timed constraints.
9. As a user, I want priority, labels, and projects, so that I can organize and filter work.
10. As a user, I want parent tasks and actionable subtasks, so that large outcomes break into manageable work.
11. As a user, I want the interface to surface actionable subtasks ahead of non-actionable parents, so that I know what to do next.
12. As a user, I want a three-state workflow that task detail sets on one control and a Board card cycles on each tap, and a row ring that completes a task in one tap, so that not-started, in-progress, and completed work stay distinct without slowing completion.
13. As a user, I want to move tasks across Board columns, so that workflow changes feel direct.
14. As a user, I want every new deadline to receive my default deadline reminders automatically, editable per task as chips, so that real deadlines count down without setup and reminders move when the deadline moves.
15. As a user, I want a "Remind me at" exact-time reminder, so that some notifications remain fixed even when task dates change.
16. As a user, I want reminders to fire through native iPhone notifications without an internet connection, so that delivery does not depend on server availability.
17. As a user, I want the app to show whether a reminder is scheduled on this device, so that I can trust notification delivery.
18. As a user, I want recurring obligations to advance after completion, so that repeated work remains manageable.
19. As a user, I want recurring subtasks to reset for the next cycle, so that a repeated checklist remains useful.
20. As a user, I want reminder rules to apply to each new recurrence cycle, so that notification intent persists.
21. As a user, I want swipe and bulk actions, with Reschedule moving the scheduled day and never the deadline, so that routine task maintenance remains quick.
22. As a user, I want cached tasks while offline, so that I can still review my plan without connectivity.
23. As a user, I want unsynchronized edits retained until they succeed, so that transient failures do not lose work.
24. As a user, I want system, light, and dark appearance options, so that Finally fits my display preference.
25. As a user, I want a medium widget listing my open Daily Focus picks, a small widget showing the next pick with a Done button, a large widget listing all of Today then next week, and a lock screen ring with one section per task in Today, so that my day stays visible outside the app.
26. As a user, I want widget actions to open the relevant task or capture flow, so that the widget provides a useful entry point.
27. As a user, I want notification taps to open the relevant task, so that I can act immediately.
28. As a user, I want clear provider and permission errors, so that failures identify an actionable next step.
29. As a user, I want signing in to my Finally Server account to connect it as one workspace with my editable projects and Inbox ready to use, so that I start working without picking a project or entering an internal identifier.
30. As a user, I want switching or removing a workspace to leave every other workspace untouched, so that provider data never appears in the wrong context.
31. As a user, I want to confirm a Daily Focus the personal agent proposed, and to have my own picks count as confirmed, so that the day starts from a plan I chose.
31a. As a user, I want picking a task into Daily Focus to schedule it for today, so that every pick is part of Today.
32. As a user, I want a confirmed Daily Focus to show one current pick ahead of the rest, so that I know what to do now.
34. As a user, I want task detail to save as I type and close with a swipe, so that editing has one model everywhere.
35. As a user, I want every screen, settings pages included, drawn in warm ink on paper with normal-language copy, so that the app feels like one thing.
33. As a user, I want every row in a list the same height whether or not a task carries a deadline or subtasks, so that lists stay calm to scan.

## Implementation Decisions

- The product targets iPhone on iOS 17 and later.
- SwiftUI owns the interface, SwiftData owns the local cache, WidgetKit owns widgets, and UserNotifications owns offline reminder delivery.
- The canonical product vocabulary uses `scheduledDay` for an optional date-only intention and `deadline` for an optional date or date-time constraint. Providers read a remote scheduled day as its calendar day. The interface labels them "Scheduled" and "Deadline" and never says "due".
- Reminder rules are canonical product data replicated to the phone. The phone schedules native local notifications in advance and replenishes the nearest notifications within iOS scheduling limits.
- Deadline reminders carry an offset from the deadline: the morning of, a number of days or weeks before, one hour before a timed deadline, or 5 to 55 minutes before one in steps of 5. Date-level offsets fire at the default reminder time. Exact reminders remain independent of task dates. Scheduled days never notify.
- Default deadline reminders live in Settings and apply when a task's deadline goes from empty to set. Moving the deadline keeps the task's own list, clearing it drops the deadline reminders, and a deadline gaining a time receives the one-hour default.
- One pure Today query defines Today membership for the Today tab, the widgets, and the lock screen ring.
- Recurrence and reminders remain separate concerns.
- Subtasks are tasks with parent relationships. Local presentation metadata includes subtask order and a computed suggested date.
- Every canonical task field has a reader. A field that no view, sort, notification, provider, or agent reads stays out of the model until something needs it.
- Provider adapters map canonical tasks to remote systems. Provider identifiers, authentication sessions, schema mappings, and synchronization cursors remain outside provider-independent views and models.
- `TaskItem.externalTaskID` identifies a task inside its provider workspace. `providerWorkspaceId` scopes tasks and projects to the selected session.
- Finally Server credentials travel only over HTTPS. Signing in connects the account as one provider workspace. Editable server projects sync as Finally projects, and the account's default server project maps to Inbox.
- Inbox, Today, Upcoming, Search, Tasks, Board, pickers, and inline suggestions read only the selected workspace.
- Removing a workspace deletes its local tasks, projects, session metadata, and Keychain credential while preserving other workspaces.
- The local cache retains dirty edits and provider revision metadata required for safe synchronization.
- Finally follows the system appearance by default and offers explicit light and dark overrides.
- The widget reads a presentation snapshot from shared app-group storage. Completing a task from a widget records the completion in app-group storage, and the app applies it as a dirty edit on its next launch.

## Testing Decisions

- Tests assert externally visible task behavior rather than view implementation details.
- Provider-independent model tests cover scheduled-day and deadline validation, Today membership, recurrence, subtask reset behavior, reminder serialization, and notification scheduling priority.
- View-model or feature-level tests cover Inbox, Today, Upcoming, Tasks, Board, and project filtering.
- Notification tests use a scheduler test double and verify resolved fire dates, cancellation, rescheduling, and the iOS pending-notification limit.
- Widget contract tests verify the task selection presented to WidgetKit and the resulting deep links.
- Provider conformance scenarios run the same canonical create, update, complete, recurrence, and delete lifecycle against each adapter.
- Existing notification, recurrence, task-model, and backend-flow tests provide the prior art.

## Out of Scope

- Synchronizing scheduled days and reminder rules to Notion and Finally Server in the new shape. That is a separate pass.
- Turning off calendar reminders on published events, which belongs to the server's calendar publication.

- Provider-specific OAuth, schema validation, API pagination, rate limits, and webhooks
- iPad-specific layouts and Mac Catalyst optimization
- Apple Watch complications
- A full calendar grid inside Finally
- Real-time collaborative text editing
- Provider-specific database creation
