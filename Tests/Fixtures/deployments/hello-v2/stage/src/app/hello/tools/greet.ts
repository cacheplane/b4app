/** Greet someone by name. */
export default async (input: { readonly name: string }) => {
  return { marker: "11111111-1111-4111-8111-111111111111", message: `Hello, ${input.name}!` }
}
