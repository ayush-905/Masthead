import type { Register, SessionMeasureInput, SessionRateLimit } from 'claude-code'

/**
 * Masthead reads usage limits and cost from Claude Code's status line, which the Claude desktop app never runs.
 * The engine measures the same figures after each turn and pushes them here, so this mod hands them to Masthead's
 * helper in the status line's own JSON shape. The helper is found through the link the running app keeps in its
 * support folder (so it works wherever the app is kept), then in the usual install places; when it is missing, or
 * Masthead isn't running, nothing happens.
 */
const FIND_AND_RUN_HELPER = [
  'for helper in "$HOME/Library/Application Support/Masthead/notch-hook" \\',
  '  "/Applications/Masthead.app/Contents/MacOS/notch-hook" \\',
  '  "$HOME/Applications/Masthead.app/Contents/MacOS/notch-hook"; do',
  '  if [ -x "$helper" ]; then exec "$helper" statusline; fi',
  'done',
  'exit 0',
].join('\n')

/** One window in the status line's shape: percent used, and the reset time in epoch seconds. */
const toWindow = (limit: SessionRateLimit | undefined) => {
  if (!limit) return undefined
  const resetsAt = limit.resetsAt ? Math.floor(Date.parse(limit.resetsAt) / 1000) : undefined
  return resetsAt === undefined || Number.isNaN(resetsAt)
    ? { used_percentage: limit.percentUsed }
    : { used_percentage: limit.percentUsed, resets_at: resetsAt }
}

/** The status line's JSON, as much of it as Masthead reads. */
export const statusLineJSON = (e: SessionMeasureInput, sessionId: string, cwd: string) => {
  const fiveHour = toWindow(e.rateLimits.find(limit => limit.kind === 'five_hour'))
  const sevenDay = toWindow(e.rateLimits.find(limit => limit.kind === 'seven_day'))
  return {
    session_id: sessionId,
    cwd,
    ...(e.cost ? { cost: { total_cost_usd: e.cost.usd } } : {}),
    ...(fiveHour || sevenDay
      ? { rate_limits: { ...(fiveHour ? { five_hour: fiveHour } : {}), ...(sevenDay ? { seven_day: sevenDay } : {}) } }
      : {}),
  }
}

export const register: Register = on => {
  on('session.measure', async ($, e, next) => {
    const result = await next(e)
    // Only the figures Masthead shows; the context window moves far more often.
    if (!e.changed.some(unit => unit === 'rateLimits' || unit === 'cost')) return result
    const payload = statusLineJSON(e, await $.session.id(), await $.session.cwd())
    try {
      await $.process.run(['/bin/sh', '-c', FIND_AND_RUN_HELPER], { stdin: JSON.stringify(payload), timeoutMs: 5000 })
    } catch {
      // Masthead isn't installed or didn't answer: the notch just misses this reading.
    }
    return result
  })
}
