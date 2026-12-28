import { agent } from "@b4run/sdk"

export default agent({
  model: "gpt-5.4-mini",
  systemPrompt: "Group the supplied release issues by urgency. List the blockers first, then the follow-ups. Use only facts provided by the user.",
})
