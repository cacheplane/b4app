import { fileURLToPath } from "node:url"
import { materializeResolvedRouteGraph } from "@b4run/cli/runtime"

const appRoot = fileURLToPath(new URL("../..", import.meta.url))

export const graph = await materializeResolvedRouteGraph({
  appRoot,
  routeFile: fileURLToPath(new URL("../../src/app/release-notes/index.js", import.meta.url)),
  routeId: "/release-notes",
  routePath: "/release-notes",
})
