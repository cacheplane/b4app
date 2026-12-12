# Connections and B4 projects

The help behind each ⓘ in Settings. Every section answers one field.

## Status

Each connection and B4 project shows its state as an icon. Hover over it, or use VoiceOver, to hear it in words.

- A check in a dark circle means connected.
- A turning ring means a check is running. When the server doesn't answer, the check tries three times, a second and then three seconds apart, and the line under the name says which try it is on.
- A red "!" means it needs you: the sign-in expired, the server can't be reached, the runtime needs an update, or the plan's limit is reached. The line under the name says which.
- An empty ring means it hasn't been checked yet.

## Usage

Codex and Claude show the plan's two windows: the 5-hour window and the weekly window. Each has the share used and the time until it resets. A window turns red at 90%.

- Codex reports its windows whenever the app asks, so they're current after every check.
- Claude reports them only while it's working. The card says how old the reading is, and shows nothing until the first turn.

B4 has no plan limits. Its card shows the tokens its turns used today and this week (the week starts on Monday).

Your phone shows the same usage: the Mac sends each connection's latest figures through your hub. Token totals are counted on the Mac, so when you look at them on another day, the card names the day they cover instead of saying "Today".

## Server

On your Mac, open **Settings → Connections → + → Agent Protocol or B4**. Select the profile your deployment supports. Use **Agent Protocol** for a standard server or **B4** for one that supports B4 recovery and permissions.

Enter the deployment address, including any base path. Use HTTPS for remote servers. Local servers can use an address such as `http://127.0.0.1:8080`. Leave credentials, queries and fragments out of the address.

For a managed project, start it from **B4 projects**. Once it is ready, select **Connect an agent**. The app uses the address of the server it started. Managed projects support **None** only. The Mac can verify the launcher but cannot confirm which process receives a key when a worker reloads.

## Agent

Select **Find chat agents**, choose a compatible agent from the catalog and select **Add**. Discovery checks the agent’s message schemas without starting a conversation. The Mac verifies your selection again when you save.

To change the server, profile or agent, add another connection. You can edit the name or authentication in place. Conversations on these new connections remain disabled during rollout. Older B4 conversations stay available to read.

## API key

Choose **None**, **Bearer token** or **Named header** explicitly. For a named header, enter the header name and its entire value. For example, a server may require `X-API-Key`. Your Mac stores the value in Keychain and clears the field when you submit it.

In **Edit**, keep the existing authentication, replace it or select **None**. Changing authentication clears pending approvals for that connection. Check the server for any work that may still be running.

## B4 project folder

A B4 project is a B4 app on this Mac that the app runs for you. Choose the folder that holds its `b4.config`.

Attaching runs the project's code: the app runs its config and routes with Node to find its agents, and starting it runs its server. Attach only projects you trust.

## Mode

- **Dev** runs `b4 dev`, which reloads when you save a file. A reload can replace the runtime in the middle of a turn.
- **Source** runs `b4 start`, which doesn't reload.

## Port

The port the project's server listens on, on `127.0.0.1` only. Leave it empty and the app picks a free port once, when you attach the project, and keeps it.

## Env file

A file of environment variables for the project's server. It defaults to `<project>/.env` when that file exists.

The app passes the file to the server and never reads it itself.
