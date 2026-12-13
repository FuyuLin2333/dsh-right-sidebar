/**
 * dsh-right-sidebar, browser half - rewired onto the shipped right Sidebar.
 *
 * Upstream rendered itself into a `details.overlay` seat that this dsh build
 * does not mount. This half registers a right-Sidebar tab type instead, with a
 * guide entry so the entry point lives inside the Sidebar, and adapts the
 * dock's `layout` face onto `ctx.sidebarRight` so the panel component reads the
 * same four methods it always did.
 */
import type { ClientContext } from '@deepseek-ai/dsh-client-runtime/client'
import type {} from '@deepseek-ai/dsh-client-locale/client'
import { outputDockDefinition } from './collect.ts'
import { OutputDockHeaderButton, OutputDockPanel } from './DockPanel.tsx'
import { en, NS, zh } from './locales.ts'
import { injectDockStyles } from './style.ts'
import { outputDockViewDefinition } from './view.ts'

/** Tab kind and registration id of the outputs page. */
const DOCK_KIND = 'output'
const DOCK_ID = 'dsh-right-sidebar'

/** Surface name the dock compares the active surface against. */
const OUTPUT_SURFACE = 'output-dock'

/**
 * Resolve a workspace-relative path against the Session's directory.
 *
 * Local on purpose: the host's module table does not expose the runtime's
 * subpath exports to third-party client plugins, so importing the helper
 * would break activation.
 * @param cwd - the Session working directory, when it has one.
 * @param path - an absolute path, or one relative to `cwd`.
 * @returns the path to hand to the workspace opener.
 */
function resolveWorkspacePath(cwd: string | undefined, path: string): string {
  if (/^(?:[A-Za-z]:[\\/]|[\\/])/.test(path) || cwd === undefined || cwd === '') return path
  const base = cwd.replace(/[\\/]+$/, '')
  const rest = path.replace(/^\.?[\\/]+/, '')
  const slash = base.includes('\\') && !base.includes('/') ? '\\' : '/'
  return `${base}${slash}${rest}`
}

/** Required services for the dock surfaces. */
export const inject = [
  'slots',
  'locale',
  'sessions',
  'workspaces',
  'sidebarRight',
  'sidebarRightTabs',
]

/**
 * Client plugin body: install dictionaries and styles, register the outputs
 * tab type with its guide entry, and mount the page body in the right Sidebar.
 * @param ctx - client root context.
 */
export function apply(ctx: ClientContext): void {
  const t = ctx.locale.bind(NS)
  const openPath = (path: string): void => {
    const list = ctx.sessions.list.getSnapshot()
    const cwd = list.current === undefined ? undefined : list.byId[list.current]?.cwd
    void ctx.workspaces.openPath(resolveWorkspacePath(cwd, path))
  }

  const listeners = new Set<() => void>()
  const notify = (): void => {
    for (const listener of [...listeners]) listener()
  }

  /**
   * The dock's four-method view of the column, mapped onto `ctx.sidebarRight`:
   * opening the outputs page is a page open, collapsing is the column toggle,
   * and the "surface" is simply whether the column is showing.
   */
  const layout = {
    openDetails: (_surface?: string): void => {
      ctx.sidebarRight.openTab(DOCK_KIND)
      notify()
    },
    closeDetails: (): void => {
      if (ctx.sidebarRight.isExpanded()) ctx.sidebarRight.toggleExpanded()
      notify()
    },
    getDetailsSurface: (): string | null =>
      (ctx.sidebarRight.isExpanded() ? OUTPUT_SURFACE : null),
    subscribeDetailsSurface: (onChange: () => void): (() => void) => {
      listeners.add(onChange)
      return () => {
        listeners.delete(onChange)
      }
    },
  }

  ctx.effect(() => ctx.locale.register(NS, { zh, en }), 'output-dock: dictionaries')
  ctx.effect(injectDockStyles, 'output-dock: styles')
  // The upstream conversation-event and conversation-view registrations are
  // gone: this host has no such services, so the collection layer is local.
  void outputDockDefinition
  void outputDockViewDefinition

  ctx.effect(
    () =>
      ctx.sidebarRightTabs.register({
        id: DOCK_ID,
        kind: DOCK_KIND,
        // DSH 0.3 passes the opened address; this is a page type, so it has none.
        title: (_address: string) => t('dock.title'),
        guide: [
          {
            id: 'outputs',
            order: 40,
            title: () => t('dock.title'),
            description: () => t('dock.openCatalog'),
          },
        ],
      }),
    'output-dock: tab type',
  )

  ctx.effect(
    () =>
      ctx.slots.inject('sidebar.right.pane.tab', () =>
        ctx.slots.register(
          {
            name: 'sidebar.right.pane.tab',
            key: DOCK_ID,
            locale: NS,
            inject: () => ({ sessions: ctx.sessions, layout, openPath }),
          },
          OutputDockPanel,
        ),
      ),
    'output-dock: panel',
  )

  // The toggle lives in the Session header, beside the workspace opener, so it
  // is reachable from the conversation itself rather than from inside the dock.
  ctx.effect(
    () =>
      ctx.slots.inject('conversation.session.header.utilities', () =>
        ctx.slots.register(
          {
            name: 'conversation.session.header.utilities',
            id: 'output-dock-header',
            // The workspace opener sits at -10; this keeps the dock to its left.
            order: -20,
            locale: NS,
            inject: () => ({ sessions: ctx.sessions, layout, openPath }),
          },
          OutputDockHeaderButton,
        ),
      ),
    'output-dock: header button',
  )
}
