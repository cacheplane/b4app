import { defineAuth, reject } from "@b4run/sdk"

export default defineAuth({
  authenticate({ headers }) {
    const owner = process.env.B4_TRIAL_TOKEN
    const peer = process.env.B4_TRIAL_PEER_TOKEN
    if (!owner || !peer || owner === peer || /\s/.test(owner) || /\s/.test(peer)) {
      return reject(401)
    }
    if (headers.authorization === "Bearer " + owner) return { id: "trial-owner" }
    if (headers.authorization === "Bearer " + peer) return { id: "trial-peer" }
    return reject(401)
  },
})
