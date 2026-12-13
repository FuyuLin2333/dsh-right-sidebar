/**
 * Local collection layer (browser half).
 *
 * Upstream derived its entries from two client services this host does not
 * ship (`conversationEvents` node definitions and `conversationViews` view
 * builders). This module derives the same `OutputDockSnapshot` from the
 * conversation snapshot itself, and is also the fallback when the host-side
 * log route returns nothing.
 *
 * It does not assume a node path: the snapshot is walked for any tool call,
 * whatever container holds it (`nodes`, `chat`, `partial`, `runningCalls`, …).
 */
import { kindOfPath } from '../formats.ts'
import type { OutputDockSnapshot, OutputEntry } from './contract.ts'
import { argumentsOf, identity, pathsOfCall } from '../extract-paths.ts'

/** Walk guards: a snapshot can carry large payloads (attachments, views). */
const MAX_DEPTH = 12
const MAX_VISITS = 60_000

/** One tool call the walk found, with the turn/seq it inherits. */
interface FoundCall {
  name: string
  args: Record<string, unknown>
  turn: number | undefined
  seq: number | undefined
}

/**
 * Walk any structure for tool-call shapes.
 * @param value - current value.
 * @param depth - recursion depth.
 * @param turn - nearest ancestor turn.
 * @param seq - nearest ancestor seq.
 * @param budget - mutable remaining-visit counter.
 * @returns every tool call found, in document order.
 */
function findCalls(
  value: unknown,
  depth: number,
  turn: number | undefined,
  seq: number | undefined,
  budget: { left: number },
): FoundCall[] {
  if (depth > MAX_DEPTH || budget.left <= 0 || value === null || typeof value !== 'object') return []
  budget.left -= 1

  if (Array.isArray(value)) {
    const collected: FoundCall[] = []
    for (const item of value) {
      collected.push(...findCalls(item, depth + 1, turn, seq, budget))
      if (budget.left <= 0) break
    }
    return collected
  }

  const node = value as Record<string, unknown>
  const nextTurn = typeof node.turn === 'number' ? node.turn : turn
  const nextSeq = typeof node.seq === 'number' ? node.seq : seq

  const found: FoundCall[] = []
  // A finalized assistant block marks itself `kind: 'tool-call'`; an in-flight
  // call (`runningCalls`) carries name + arguments without the marker.
  const isMessage = node.kind === 'user' || node.kind === 'assistant'
  const looksLikeCall = !isMessage && typeof node.name === 'string'
    && (node.argsRaw !== undefined || node.arguments !== undefined || node.args !== undefined)
  if (looksLikeCall) {
    const name = typeof node.name === 'string' ? node.name : ''
    const raw = node.argsRaw ?? node.arguments ?? node.args
    found.push({ name, args: argumentsOf(raw), turn: nextTurn, seq: nextSeq })
  }

  for (const key of Object.keys(node)) {
    if (key === 'argsRaw' || key === 'arguments' || key === 'args') continue
    const child = node[key]
    if (child === null || typeof child !== 'object') continue
    found.push(...findCalls(child, depth + 1, nextTurn, nextSeq, budget))
    if (budget.left <= 0) break
  }
  return found
}

/**
 * Derive the dock's deduped entry list from a conversation snapshot.
 * @param snapshot - the session's conversation snapshot.
 * @returns every previewable output the session produced, in first-seen order.
 */
export function collectFromSnapshot(snapshot: unknown): OutputDockSnapshot {
  const calls = findCalls(snapshot, 0, undefined, undefined, { left: MAX_VISITS })
  if (calls.length === 0) return { entries: [] }

  const entries = new Map<string, OutputEntry>()
  let fallbackTurn = 0

  for (const call of calls) {
    fallbackTurn += 1
    const turn = call.turn ?? fallbackTurn
    const seq = call.seq ?? 0
    for (const path of pathsOfCall(call.name, call.args)) {
      const key = identity(path)
      const previous = entries.get(key)
      if (previous === undefined) {
        entries.set(key, {
          path,
          kind: kindOfPath(path),
          firstTurn: turn,
          lastTurn: turn,
          lastSeq: seq,
        })
      } else {
        entries.set(key, { ...previous, lastTurn: turn, lastSeq: seq })
      }
    }
  }

  return { entries: [...entries.values()] }
}
