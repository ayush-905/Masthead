import type { SessionMeasureInput } from 'claude-code'
import { expect, test } from 'claude-code/testing'

const measurement: SessionMeasureInput = {
  context: { window: 200000 },
  rateLimits: [
    { kind: 'five_hour', percentUsed: 42, resetsAt: '2026-12-05T10:00:00Z' },
    { kind: 'seven_day', percentUsed: 12.5 },
  ],
  cost: { usd: 1.25 },
  changed: ['rateLimits', 'cost'],
}

const ran = { exitCode: 0, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false }

type Run = { argv: readonly string[]; stdin?: string }

test('usage and cost reach Masthead in the status line shape', async ($, on) => {
  const runs: Run[] = []
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('session.id', () => ({ value: 'session-1' }))
  on('session.cwd', () => ({ value: '/Users/you/code/api' }))
  on('process.run', (_, e) => {
    runs.push({ argv: e.argv, stdin: e.init?.stdin })
    return { value: ran }
  })

  await $.session.measure(measurement)

  expect(runs.length).toBe(1)
  expect(runs[0]?.argv[0]).toBe('/bin/sh')
  const sent = JSON.parse(runs[0]?.stdin ?? '{}')
  expect(sent.rate_limits).toEqual({
    five_hour: { used_percentage: 42, resets_at: 1796464800 },
    seven_day: { used_percentage: 12.5 },
  })
  expect(sent.cost).toEqual({ total_cost_usd: 1.25 })
  expect(sent.session_id).toBe('session-1')
  expect(sent.cwd).toBe('/Users/you/code/api')
})

test('a context-only measurement sends nothing', async ($, on) => {
  const runs: Run[] = []
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('process.run', (_, e) => {
    runs.push({ argv: e.argv })
    return { value: ran }
  })

  await $.session.measure({ ...measurement, changed: ['context'] })

  expect(runs.length).toBe(0)
})

test('a missing or failing helper never breaks the session', async ($, on) => {
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('process.run', () => ({ deny: 'no such file' }))

  await expect($.session.measure(measurement)).resolves.toEqual({ changed: ['rateLimits', 'cost'] })
})
