## 2027-01-01: Recover the public answer after interruption

The private signed Mac coordinator at `4fb9f7d8` reconnected to the same Run, stopped the live request and restored the partial answer on restart. A follow-up asked for the code from a previously approved fixture tool. The durable reply contained that exact code in a text block after an empty thinking block with a signature. The Mac showed “Unsupported protocol content.” The bundled CLI agreed with the Mac, so agreement between those two readers alone could not verify recall.

The regression reproduced a missing public answer before the change. The adapter now ignores an empty thinking block with a nonempty signature when assembling the answer. It keeps the original wire form and never copies the signature to the public text. A signature is opaque provider data and conveys no authority. A message with no text, a populated thinking block, an unsigned thinking block or a tool block still has no plain reply.

The focused adapter, operation and permission run passed 37 tests in five suites. The full Swift formatting and target dependency checks passed. The signed follow-up is a separate gate.
