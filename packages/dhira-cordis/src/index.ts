/**
 * Minimal Cordis-compatible framework shim for Dhira.
 * Provides Context, Service base class, and event system following DeepSeek Harness patterns.
 * @module @dhira/dsh-cordis
 */

/** Well-known symbol for service initialization lifecycle. */
export const ServiceInit = Symbol('dhira.service.init')

/** Well-known symbol for service disposal lifecycle. */
export const ServiceDispose = Symbol('dhira.service.dispose')

/** Simple structured logger. */
export class Logger {
  info(message: string, ...args: unknown[]): void {
    console.log(`[info] ${message}`, ...args)
  }
  warn(message: string, ...args: unknown[]): void {
    console.warn(`[warn] ${message}`, ...args)
  }
  error(message: string, ...args: unknown[]): void {
    console.error(`[error] ${message}`, ...args)
  }
  debug(message: string, ...args: unknown[]): void {
    console.debug(`[debug] ${message}`, ...args)
  }
}

/** Event listener type. */
type ListenerFn = (...args: unknown[]) => unknown

/** Event entry with dispatch mode. */
interface EventEntry {
  mode: 'emit' | 'waterfall' | 'parallel' | 'serial' | 'bail'
  listeners: ListenerFn[]
}

/** Cordis-compatible Context. Services register here and are looked up by key. */
export class Context {
  private readonly services = new Map<string, unknown>()
  private readonly events = new Map<string, EventEntry>()
  readonly logger = new Logger()

  /** Register a service instance under a key. */
  provide<K extends string>(key: K, service: unknown): void {
    if (this.services.has(key)) {
      throw new Error(`dhira-cordis: service ${key} already provided`)
    }
    this.services.set(key, service)
  }

  /** Retrieve a registered service by key. */
  get<K extends string>(key: K): unknown {
    const service = this.services.get(key)
    if (service === undefined) {
      throw new Error(`dhira-cordis: service ${key} not found`)
    }
    return service
  }

  /** Check if a service is registered. */
  has(key: string): boolean {
    return this.services.has(key)
  }

  /** Declare an event with a dispatch mode. */
  declareEvent<K extends string>(key: K, mode: 'emit' | 'waterfall' | 'parallel' | 'serial' | 'bail'): void {
    if (this.events.has(key)) return
    this.events.set(key, { mode, listeners: [] })
  }

  /** Subscribe to an event. Returns a disposer. */
  on<K extends string>(
    key: K,
    listener: ListenerFn,
    _options?: { mode?: 'emit' | 'waterfall' | 'parallel' | 'serial' | 'bail' },
  ): () => void {
    const entry = this.events.get(key)
    if (!entry) {
      this.events.set(key, { mode: 'emit', listeners: [listener] })
      return () => {
        const e = this.events.get(key)
        if (e) {
          e.listeners.splice(e.listeners.indexOf(listener), 1)
        }
      }
    }
    entry.listeners.push(listener)
    return () => {
      const idx = entry.listeners.indexOf(listener)
      if (idx !== -1) entry.listeners.splice(idx, 1)
    }
  }

  /** Emit an event (fire and forget). */
  emit<K extends string>(key: K, ...args: unknown[]): void {
    const entry = this.events.get(key)
    if (!entry) return
    for (const listener of entry.listeners) {
      try {
        listener(...args)
      } catch (error) {
        this.logger.warn(`dhira-cordis: event listener for ${String(key)} threw`, error)
      }
    }
  }

  /** Waterfall dispatch: each listener receives (args..., next) and must call next(). */
  async waterfall<K extends string>(
    key: K,
    ...args: unknown[]
  ): Promise<unknown> {
    const entry = this.events.get(key)
    if (!entry) return undefined
    let result: unknown = undefined
    let index = 0
    const next = async (): Promise<unknown> => {
      index++
      if (index < entry.listeners.length) {
        const listener = entry.listeners[index]
        if (!listener) return result
        return listener(...args, next)
      }
      return result
    }
    if (entry.listeners.length === 0) return undefined
    const firstListener = entry.listeners[0]
    if (!firstListener) return undefined
    result = firstListener(...args, next)
    if (result && typeof (result as Promise<unknown>).then === 'function') {
      return (result as Promise<unknown>).then(() => next())
    }
    return next()
  }

  /** Bail dispatch: returns first non-undefined result. */
  bail<K extends string>(
    key: K,
    ...args: unknown[]
  ): unknown | undefined {
    const entry = this.events.get(key)
    if (!entry) return undefined
    for (const listener of entry.listeners) {
      const result = listener(...args)
      if (result !== undefined) return result
    }
    return undefined
  }

  /** Parallel dispatch: await all listeners. */
  async parallel<K extends string>(key: K, ...args: unknown[]): Promise<void> {
    const entry = this.events.get(key)
    if (!entry) return
    await Promise.all(entry.listeners.map(listener => {
      const result = listener(...args)
      if (result && typeof (result as Promise<unknown>).then === 'function') return result as Promise<unknown>
      return Promise.resolve()
    }))
  }

  /** Serial dispatch: await each listener in order, return last result. */
  async serial<K extends string>(key: K, ...args: unknown[]): Promise<unknown> {
    const entry = this.events.get(key)
    if (!entry) return undefined
    let result: unknown = undefined
    for (const listener of entry.listeners) {
      const r = listener(...args)
      result = r && typeof (r as Promise<unknown>).then === 'function' ? await (r as Promise<unknown>) : r
    }
    return result
  }

  /** Register an effect with init/dispose lifecycle. Returns a disposer. */
  effect(
    _init: () => Promise<void> | void,
    _dispose?: () => Promise<void> | void,
    _name?: string,
  ): () => void {
    let disposed = false
    const disposer = async (): Promise<void> => {
      if (disposed) return
      disposed = true
      if (_dispose) {
        try { await _dispose() } catch (error) {
          this.logger.warn('dhira-cordis: effect dispose failed', error)
        }
      }
    }
    try {
      const result = _init()
      if (result && typeof (result as { then?: unknown }).then === 'function') {
        void (result as Promise<unknown>).catch(error => {
          this.logger.error('dhira-cordis: effect init failed', error)
        })
      }
    } catch (error) {
      this.logger.error('dhira-cordis: effect init threw', error)
    }
    return () => { void disposer() }
  }
}

/** Base class for Cordis-compatible services. */
export class Service {
  readonly ctx: Context
  protected readonly logger: Logger

  constructor(ctx: Context, _unitName: string) {
    this.ctx = ctx
    this.logger = new Logger()
  }

  /** Lifecycle: called when the service is activated. Subclasses override [ServiceInit]. */
  async [ServiceInit](): Promise<void> {
    // default: no-op
  }

  /** Lifecycle: called when the service is disposed. Subclasses override [ServiceDispose]. */
  async [ServiceDispose](): Promise<void> {
    // default: no-op
  }
}

export type { ListenerFn }
