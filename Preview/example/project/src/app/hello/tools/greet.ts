/** Greet someone by name. */
export default async (input: { readonly name: string }) => {
  return { marker: "0656cff5-ebf2-4de6-aba9-a4523db16e2d", message: `Hello, ${input.name}!` }
}
