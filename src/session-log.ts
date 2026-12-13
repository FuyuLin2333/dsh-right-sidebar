/**
 * Host-half collection: read the durable session log and derive the dock's
 * entries from it.
 *
 * The browser half cannot see tool calls (this host does not hand them to
 * client plugins), but the host's own session log carries every `tool/call`
 * event with its full arguments. That log is what the official deliverables
 * surface reads too, so the dock reads it the same way.
 */
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { zstdDecompressSync } from 'node:zlib'
import { acceptable, argumentsOf, identity, pathsOfCall } from './extract-paths.ts'
import { kindOfPath } from './formats.ts'

/** One previewable output, matching the browser half's entry shape. */
export interface SessionLogEntry {
  path: string
  kind: string
  /** Bytes on disk, so the listing shows sizes for every file type. */
  size: number
  firstTurn: number
  lastTurn: number
  lastSeq: number
}

/** Zstd frame magic, little-endian. */
const FRAME_MAGIC = Buffer.from([0x28, 0xb5, 0x2f, 0xfd])

/** Session ids are opaque but never contain separators. */
const SAFE_SESSION_ID = /^[A-Za-z0-9_-]{1,128}$/

/** The profile home that holds `sessions/`. */
function homeDirectory(): string {
  const fromEnv = process.env.DSH_HOME
  return fromEnv !== undefined && fromEnv !== '' ? fromEnv : join(homedir(), '.dsh')
}

/**
 * Locate one session's log across every workspace bucket.
 *
 * The id the browser holds is not always spelled like the directory name
 * (`session-<uuid>` vs bare `<uuid>`), so both spellings are tried.
 * @param sessionId - the session id from the browser.
 * @returns the log path, or undefined when no bucket holds it.
 */
function findLog(sessionId: string): string | undefined {
  const trimmed = sessionId.trim()
  if (!SAFE_SESSION_ID.test(trimmed)) return undefined
  const bare = trimmed.replace(/^session-/, '')
  const names = [...new Set([trimmed, `session-${bare}`, bare])]

  const root = join(homeDirectory(), 'sessions')
  if (!existsSync(root)) return undefined
  let buckets: string[]
  try {
    buckets = readdirSync(root)
  } catch {
    return undefined
  }
  for (const bucket of buckets) {
    for (const name of names) {
      const candidate = join(root, bucket, name, 'session.v4.jsonl.zstd')
      if (existsSync(candidate)) return candidate
    }
  }
  return undefined
}

/**
 * Decompress a multi-frame zstd log.
 *
 * The log is written frame by frame, so a single stream decompressor stops at
 * the first frame boundary. Slicing on the frame magic and decompressing each
 * slice separately recovers every record; a slice that fails is skipped rather
 * than aborting the read.
 * @param buffer - the raw log bytes.
 * @returns the concatenated plain-text records.
 */
function decompressFrames(buffer: Buffer): string {
  const cuts: number[] = []
  let index = buffer.indexOf(FRAME_MAGIC, 0)
  while (index !== -1) {
    cuts.push(index)
    index = buffer.indexOf(FRAME_MAGIC, index + FRAME_MAGIC.length)
  }
  if (cuts.length === 0) return ''
  cuts.push(buffer.length)

  const parts: Buffer[] = []
  for (let i = 0; i < cuts.length - 1; i += 1) {
    const slice = buffer.subarray(cuts[i], cuts[i + 1])
    try {
      parts.push(zstdDecompressSync(slice))
    } catch {
      // A damaged or interleaved frame: keep the records already recovered.
    }
  }
  return Buffer.concat(parts).toString('utf8')
}

/** One `tool/call` event reduced to what the extractor needs. */
interface LoggedCall {
  name: string
  args: Record<string, unknown>
  turn: number
  seq: number
}

/**
 * The session's working directory, from the log's own header record.
 * @param text - the decompressed log.
 * @returns the cwd, or undefined when the header is absent.
 */
function sessionCwd(text: string): string | undefined {
  for (const line of text.split('\n')) {
    if (line === '') continue
    let event: unknown
    try {
      event = JSON.parse(line)
    } catch {
      continue
    }
    if (event === null || typeof event !== 'object') continue
    const record = event as Record<string, unknown>
    if (record.type !== 'session') continue
    return typeof record.cwd === 'string' && record.cwd !== '' ? record.cwd : undefined
  }
  return undefined
}

/** Whether a path is already absolute (drive-qualified, UNC, or rooted). */
function isAbsolutePath(path: string): boolean {
  return /^(?:[A-Za-z]:[\\/]|[\\/]{1,2})/.test(path)
}

/**
 * Anchor a relative path on the session cwd, so previews and reveal work.
 * @param cwd - the session working directory.
 * @param path - a candidate path.
 * @returns an absolute path when the cwd is known, else the input.
 */
function anchor(cwd: string | undefined, path: string): string {
  if (cwd === undefined || isAbsolutePath(path)) return path
  const base = cwd.replace(/[\\/]+$/, '')
  const rest = path.replace(/^\.?[\\/]+/, '')
  const slash = base.includes('\\') && !base.includes('/') ? '\\' : '/'
  return `${base}${slash}${rest}`
}

/**
 * Read every `tool/call` event, and every path an assistant reply mentions in
 * prose, out of one session log.
 *
 * A model often builds its output path in a shell variable, so the write site
 * names only `$zip`; the closing prose is then the only place the real file
 * name appears. Tool-call arguments still win when both name the same file.
 * @param text - the decompressed log.
 * @returns the calls in log order.
 */
function loggedCalls(text: string): LoggedCall[] {
  const calls: LoggedCall[] = []
  for (const line of text.split('\n')) {
    if (line === '') continue
    let event: unknown
    try {
      event = JSON.parse(line)
    } catch {
      continue
    }
    if (event === null || typeof event !== 'object') continue
    const record = event as Record<string, unknown>
    const data = record.data
    if (data === null || typeof data !== 'object') continue
    const payload = data as Record<string, unknown>
    const turn = typeof payload.turn === 'number' ? payload.turn : 0
    const seq = typeof record.seq === 'number' ? record.seq : 0

    if (record.type === 'tool/call') {
      calls.push({
        name: typeof payload.name === 'string' ? payload.name : '',
        args: argumentsOf(payload.arguments),
        turn,
        seq,
      })
      continue
    }
    if (record.type === 'assistant/message') {
      for (const path of mentionedPaths(payload)) {
        // A prose mention carries no tool name; the path IS the argument.
        calls.push({ name: 'mention', args: { path }, turn, seq })
      }
    }
  }
  return calls
}

/** Paths one assistant message names in its text blocks. */
function mentionedPaths(payload: Record<string, unknown>): string[] {
  const message = payload.message
  if (message === null || typeof message !== 'object') return []
  const content = (message as Record<string, unknown>).content
  if (!Array.isArray(content)) return []

  const found: string[] = []
  for (const block of content) {
    if (block === null || typeof block !== 'object') continue
    const record = block as Record<string, unknown>
    if (record.type !== 'text' || typeof record.text !== 'string') continue
    for (const match of record.text.matchAll(/[A-Za-z]:[\\/][^\s"'`<>|*?\r\n]+/g)) found.push(match[0])
    for (const match of record.text.matchAll(/(?<![:\w/\\])(?:[\w.\-]+[\\/])+[\w.\-]+\.([A-Za-z0-9]{1,12})(?![A-Za-z0-9])/g)) {
      found.push(match[0])
    }
  }
  return found.filter((path) => acceptable(path))
}

/**
 * Derive the dock's entries for one session from its durable log.
 * @param sessionId - the session to read.
 * @returns the deduped entries, first-seen order, empty when unavailable.
 */
export function collectFromSessionLog(sessionId: string): { entries: SessionLogEntry[] } {
  const file = findLog(sessionId)
  if (file === undefined) return { entries: [] }

  let text: string
  try {
    text = decompressFrames(readFileSync(file))
  } catch {
    return { entries: [] }
  }

  const entries = new Map<string, SessionLogEntry>()
  const cwd = sessionCwd(text)
  for (const call of loggedCalls(text)) {
    for (const raw of pathsOfCall(call.name, call.args)) {
      const path = anchor(cwd, raw)
      // A path the turn mentioned but that no longer exists cannot be previewed
      // or revealed, so it would only render a dead entry.
      if (!existsSync(path)) continue
      const key = identity(path)
      const previous = entries.get(key)
      if (previous === undefined) {
        let size = 0
        try {
          const stat = statSync(path)
          if (stat.isFile()) size = stat.size
        } catch {
          // A path that disappeared between existsSync and stat keeps size 0.
        }
        entries.set(key, {
          path,
          kind: kindOfPath(path),
          size,
          firstTurn: call.turn,
          lastTurn: call.turn,
          lastSeq: call.seq,
        })
      } else {
        entries.set(key, { ...previous, lastTurn: call.turn, lastSeq: call.seq })
      }
    }
  }
  return { entries: [...entries.values()] }
}
