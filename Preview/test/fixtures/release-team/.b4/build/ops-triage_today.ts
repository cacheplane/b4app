import { fileURLToPath } from "node:url"
import { materializeResolvedRouteGraph } from "@b4run/cli/runtime"

const appRoot = fileURLToPath(new URL("../..", import.meta.url))

export const graph = await materializeResolvedRouteGraph({
  appRoot,
  routeFile: fileURLToPath(new URL("../../src/app/ops/triage_today/index.js", import.meta.url)),
  routeId: "/ops/triage_today",
  routePath: "/ops/triage_today",
})
