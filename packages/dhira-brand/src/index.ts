/**
 * Branded type utility for Dhira.
 * Provides nominal typing for IDs and keys (following DeepSeek Harness patterns).
 * @module @dhira/dsh-brand
 */

/** Creates a nominal/branded type from a base type. */
export type Branded<T extends string> = string & { readonly __brand: T }

/** Brand a value as a nominal type. */
export function brandString<T extends string>(value: string): Branded<T> {
  return value as Branded<T>
}
