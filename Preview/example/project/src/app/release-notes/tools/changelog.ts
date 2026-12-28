/** Read the synthetic changelog for a version. */
export default async (input: { readonly version: string }) => ({
  marker: "ab2f1401-79ee-4793-8819-62f190b0644a",
  changes: input.version === "1.0.0" ? ["Fixed import retries", "Added CSV export"] : [],
})
