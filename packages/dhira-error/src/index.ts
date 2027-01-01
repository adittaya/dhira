/**
 * Typed error class for Dhira (following DeepSeek Harness patterns).
 * @module @dhira/dsh-error
 */

/** Base error class with a code property for typed error handling. */
export class HarnessError extends Error {
  declare readonly code: string

  constructor(message: string, code: string, options?: ErrorOptions) {
    super(message, options)
    this.code = code
    this.name = 'HarnessError'
  }
}
