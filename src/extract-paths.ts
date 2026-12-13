/**
 * Path extraction shared by both halves of the dock.
 *
 * The browser half uses it on conversation snapshots; the node half uses the
 * same rules on the durable session log, so both agree on which files count as
 * outputs.
 */
import { isInternalPath } from './client/output-policy.ts'

/** Argument keys a mutation tool may use to name its target. */
const PATH_KEYS = [
  'file_path', 'filePath', 'path', 'file', 'notebook_path', 'notebookPath',
  'target_file', 'targetFile', 'abs_path', 'absolute_path',
]

/** Tools whose first argument is a shell command line rather than a path. */
const SHELL_TOOL = /^(?:pwsh|powershell|bash|sh|shell|shell_command|run_command|exec|execute|terminal|cmd)$/i

/** Tools that write or replace content, as opposed to reading it. */
const MUTATION_TOOL = /(?:write|edit|create|apply_patch|replace|append|patch|notebook_edit|save)/i

/**
 * Shell commands are ambiguous — the same command line often reads and writes —
 * so a command only yields paths when it carries a write/export hint.
 */
const WRITE_HINT = /(?:^|[\s;&|])(?:Out-File|Set-Content|Add-Content|Export-Csv|Export-Clixml|Copy-Item|Move-Item|New-Item|Compress-Archive|tee)\b|>>?|--(?:out|output|outfile)\b|-OutFile\b|-DestinationPath\b|\bsavefig\b|\bggsave\b|to_csv|to_excel|write_csv|write\.table|\bpdf\(|\bpng\(|\bjpeg\(|\bsave\(/i

/** Normalize a path for identity comparison. */
export function identity(path: string): string {
  return path.replaceAll('\\', '/').replace(/\/+/g, '/').toLowerCase()
}

/** The file name of a path in either separator style. */
export function baseName(path: string): string {
  const normalized = path.replaceAll('\\', '/')
  const cut = normalized.lastIndexOf('/')
  return cut === -1 ? normalized : normalized.slice(cut + 1)
}

/** Strip surrounding quotes a shell line may have left on a token. */
export function unquote(value: string): string {
  let out = value.trim()
  // PowerShell raw-string / here-string prefixes survive a naive quote split.
  out = out.replace(/^[rR@]+(?=["'`])/, '')
  out = out.replace(/^["'`]+|["'`]+$/g, '')
  return out
}

/** Whether a candidate string can be listed as a produced file. */
export function acceptable(path: string): boolean {
  const trimmed = unquote(path)
  if (trimmed === '' || trimmed.length > 512) return false
  // An unexpanded variable or brace expansion is a command line, not a path.
  if (/[$%{}^]/.test(trimmed)) return false
  // A URL, a glob, or a shell redirection target is not a file on disk.
  if (/^(?:https?|ftp):/i.test(trimmed)) return false
  if (/[*?<>|]/.test(trimmed)) return false
  const name = baseName(trimmed)
  if (name === '' || name === '.' || name === '..') return false
  // Archives, office documents and other binaries carry an extension too; the
  // extension is only required to tell a file from a bare directory fragment.
  const dot = name.lastIndexOf('.')
  if (dot <= 0) return false
  const extension = name.slice(dot + 1)
  // A version suffix (`name.1`, `name.2024`) is not an extension; `7z` is.
  if (!/^[A-Za-z0-9]{1,12}$/.test(extension) || !/[A-Za-z]/.test(extension)) return false
  // Repository internals (env, node_modules, lockfiles…) still stay out.
  return !isInternalPath(trimmed)
}

/** Collect path-looking tokens out of a shell command line. */
export function pathsInCommand(command: string): string[] {
  const found: string[] = []
  const quoted = /["']([^"']+)["']/g
  let match = quoted.exec(command)
  while (match !== null) {
    if (match[1] !== undefined) found.push(match[1])
    match = quoted.exec(command)
  }
  for (const token of command.split(/\s+/)) {
    // A bare token only counts when it actually looks like a path.
    if (token.includes('.') && /[\\/]/.test(token)) found.push(token)
  }
  return found
}

/** Parse one tool call's raw arguments, tolerating a JSON string or an object. */
export function argumentsOf(raw: unknown): Record<string, unknown> {
  if (raw !== null && typeof raw === 'object') return raw as Record<string, unknown>
  if (typeof raw !== 'string') return {}
  try {
    const parsed: unknown = JSON.parse(raw)
    return parsed !== null && typeof parsed === 'object' ? parsed as Record<string, unknown> : {}
  } catch {
    return {}
  }
}

/** Quoted literals and path-shaped tokens inside one expression. */
function literalsOf(expression: string): string[] {
  const found: string[] = []
  for (const match of expression.matchAll(/['"]([^'"]+)['"]/g)) {
    if (match[1] !== undefined) found.push(match[1])
  }
  for (const token of expression.split(/\s+/)) {
    if (/[\\/]/.test(token) && /\.\w{1,12}$/.test(token)) found.push(token.replace(/^['"]|['"]$/g, ''))
  }
  return found
}

/** Assignments made inside one command line: `$var = expression`. */
function assignments(command: string): Map<string, string> {
  const map = new Map<string, string>()
  for (const match of command.matchAll(/\$([A-Za-z_]\w*)\s*=\s*([^\r\n;]+)/g)) {
    const name = match[1]
    const rhs = match[2]
    if (name !== undefined && rhs !== undefined) map.set(name, rhs.trim())
  }
  return map
}

/** Join two path pieces the way the shell would. */
function joinPath(base: string, name: string): string {
  const left = base.replace(/[\\/]+$/, '')
  const right = name.replace(/^\.?[\\/]+/, '')
  const slash = left.includes('\\') && !left.includes('/') ? '\\' : '/'
  return `${left}${slash}${right}`
}

/**
 * Evaluate one variable to the paths it can hold, following `Join-Path` and
 * other assignments. Models routinely build their output path in a variable
 * before writing it, so the literal never appears at the write site itself.
 * @param name - variable name without `$`.
 * @param vars - assignments visible in this command.
 * @param depth - recursion guard.
 * @returns candidate paths, most specific first.
 */
function evaluateVariable(name: string, vars: Map<string, string>, depth = 0): string[] {
  if (depth > 4) return []
  const rhs = vars.get(name)
  if (rhs === undefined) return []

  const joined = /^Join-Path\s+(\S+)\s+(.+)$/i.exec(rhs)
  if (joined !== null) {
    const baseExpr = joined[1] ?? ''
    const nameExpr = joined[2] ?? ''
    const bases = baseExpr.startsWith('$')
      ? evaluateVariable(baseExpr.slice(1), vars, depth + 1)
      : literalsOf(baseExpr)
    const names = literalsOf(nameExpr)
    if (bases.length > 0 && names.length > 0) {
      return bases.flatMap(base => names.map(name => joinPath(base, name)))
    }
  }
  return literalsOf(rhs)
}

/** Values written to by an explicit output switch or redirection. */
function writtenTargets(command: string): string[] {
  const vars = assignments(command)
  const found: string[] = []
  const pattern = /(?:-DestinationPath|-OutFile|-LiteralPath|--out(?:put|file)?|>>?)\s+(?:\$\{?([A-Za-z_]\w*)\}?|"([^"]+)"|'([^']+)'|(\S+))/gi
  for (const match of command.matchAll(pattern)) {
    const [, variable, doubleQuoted, singleQuoted, bare] = match
    if (variable !== undefined) found.push(...evaluateVariable(variable, vars))
    else if (doubleQuoted !== undefined) found.push(doubleQuoted)
    else if (singleQuoted !== undefined) found.push(singleQuoted)
    else if (bare !== undefined) found.push(bare)
  }
  return found
}

/**
 * Every file path one tool call names, in argument order.
 * @param name - the tool name.
 * @param args - its parsed arguments.
 * @returns the previewable paths it wrote or saved.
 */
export function pathsOfCall(name: string, args: Record<string, unknown>): string[] {
  const shellish = SHELL_TOOL.test(name)
  // `mention` is the dock's own marker for a path an assistant reply named.
  const mentioned = name === 'mention'
  if (!shellish && !mentioned && !MUTATION_TOOL.test(name)) return []

  const candidates: string[] = []
  for (const key of PATH_KEYS) {
    const value = args[key]
    if (typeof value === 'string') candidates.push(value)
  }
  if (shellish) {
    for (const key of ['command', 'cmd', 'script', 'line']) {
      const value = args[key]
      if (typeof value !== 'string' || !WRITE_HINT.test(value)) continue
      // Prefer the explicit write target; only fall back to every token when no
      // switch or redirection names one.
      const targets = writtenTargets(value)
      candidates.push(...(targets.length > 0 ? targets : pathsInCommand(value)))
    }
  }
  return candidates.filter((candidate) => acceptable(candidate)).map(unquote)
}
