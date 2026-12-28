import { agent } from "@b4run/sdk"

export default agent({
  model: "gpt-5.4-mini",
  systemPrompt: "Call changelog for the requested version. Draft release notes from the changes.",
})
