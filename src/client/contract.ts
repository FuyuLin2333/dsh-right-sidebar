/**
 * dsh-right-sidebar client contracts: entry/snapshot types plus the
 * declaration-merged business keys the runtime engine types against.
 */
import type { ConversationLocation, ConversationViewNode } from '@deepseek-ai/dsh-client-runtime/client'
import type { OutputPublication } from './output-policy.ts'

/** Preview category an output file renders as (`file` = listed but not previewable). */
export type OutputKind = 'md' | 'svg' | 'image' | 'html' | 'pdf' | 'text' | 'code'
  | 'video' | 'audio' | 'file'

/** Whether the dock can render this kind in place. */
export function isPreviewableKind(kind: OutputKind): boolean {
  return kind !== 'file'
}

/** Binary previews stay read-only; text-backed documents may be edited in place. */
export function isEditableKind(kind: OutputKind): boolean {
  return kind !== 'image' && kind !== 'pdf' && kind !== 'video' && kind !== 'audio'
    && kind !== 'file'
}

/** Every produced file is listed now, including archives and office documents. */
export function isDockVisibleKind(_kind: OutputKind): boolean {
  return true
}

/** One collected output file, first-seen deduped across turns. */
export interface OutputEntry {
  /** Host-side path as reported by the mutation tool's locations. */
  readonly path: string
  readonly kind: OutputKind
  /** Bytes on disk when the host reported them (any file type). */
  readonly size?: number
  readonly firstTurn: number
  readonly lastTurn: number
  readonly lastSeq: number
}

/** Immutable dock view snapshot: every output entry of the current session. */
export interface OutputDockSnapshot {
  readonly entries: readonly OutputEntry[]
}

export const EMPTY_OUTPUT_DOCK_SNAPSHOT: OutputDockSnapshot = { entries: [] }

/** Per-turn payload the definition publishes to the view builder. */
export interface OutputDockTurnPayload {
  readonly turn: number
  readonly produced: readonly {
    readonly seq: number
    readonly path: string
    readonly publication?: OutputPublication
  }[]
}

/** View node envelope the definition materializes. */
export interface OutputDockViewNode extends ConversationViewNode {
  readonly target: 'outputDock'
  readonly anchorSeq: number
  readonly location: ConversationLocation
  readonly data: OutputDockTurnPayload
}

declare module '@deepseek-ai/dsh-client-runtime/client' {
  interface ConversationViewSnapshotMap {
    outputDock: OutputDockSnapshot
  }
}
