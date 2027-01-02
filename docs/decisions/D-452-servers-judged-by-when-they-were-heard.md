## 2027-01-01 (the list of managed projects)

- **D-452 An answer about a managed server gives way to what was heard since.** The Mac's window learns of its B4 projects from `server.list`, read after each snapshot, from the answers to Start, Stop and the other commands, and from events. The list simply replaced what was shown. One that landed late showed a started server as stopped, dropped a project just added and brought back one just removed, and a list that could not be read emptied the page. The answer to a Start could hide that the server had stopped again. This ends what D-442 left.
  - **The rule is in `WorkspaceModel+Servers.swift`.** What is heard of a server while a list is out stands over the list, unless the list's row has a later `updatedAt`, which every write moves. A command's answer gives way to a later row. An event is shown as it comes.
  - **A removed server does not come back**, whatever arrives later, also one that the window had not shown yet. Its id is never used again.
  - **A list that could not be read changes nothing.**
  - **A stop is announced** by the coordinator, as a start is. It was only answered, so after `agent-workspace server stop` an open window showed the server as running until its next list.
