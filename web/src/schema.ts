import { z } from 'zod';
const array = <T extends z.ZodType>(item: T) => z.union([z.array(item), z.object({}).strict().transform(() => [] as z.output<T>[])]);
export const summarySchema = z.object({ handle: z.string(), owner: z.string(), label: z.string(), side: z.enum(['client', 'server']), status: z.enum(['stopped', 'running', 'faulted']) });
const nodeSchema = z.object({ path: z.string(), parentPath: z.string().optional(), id: z.string(), label: z.string(), kind: z.enum(['state', 'machine', 'hybrid']), initial: z.string().optional(), needsExitTime: z.boolean() });
const transitionSchema = z.object({ machinePath: z.string(), id: z.string(), kind: z.enum(['poll', 'trigger']), from: z.string(), to: z.string(), event: z.string().optional(), priority: z.number(), forceInstantly: z.boolean(), reenter: z.boolean(), hasGuard: z.boolean() });
export const graphSchema = z.object({ graphVersion: z.number(), rootId: z.string(), nodes: array(nodeSchema), transitions: array(transitionSchema) });
export const snapshotSchema = summarySchema.extend({ snapshotVersion: z.number(), graphVersion: z.number(), tick: z.number(), nowMs: z.number(), activePath: array(z.string()), context: z.union([z.record(z.string(), z.unknown()), z.array(z.unknown())]),
  pending: array(z.object({ machinePath: z.string(), from: z.string(), to: z.string(), transitionId: z.string(), requestedAtMs: z.number(), warning: z.boolean(), waiting: array(z.object({ statePath: z.string(), ready: z.boolean() })) })),
  lastError: z.object({ code: z.string(), phase: z.string(), statePath: z.string(), tick: z.number(), message: z.string() }).optional(),
  trace: array(z.object({ sequence: z.number(), tick: z.number(), nowMs: z.number(), kind: z.string(), statePath: z.string().optional(), transitionId: z.string().optional(), reason: z.string().optional() })),
});
export const messageSchema = z.discriminatedUnion('kind', [
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('opened'), data: z.unknown() }),
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('closed'), data: z.unknown() }),
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('list'), data: array(summarySchema) }),
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('graph'), data: graphSchema }),
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('snapshot'), data: snapshotSchema }),
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('removed'), data: z.object({ handle: z.string() }) }),
  z.object({ type: z.literal('ExHFSM'), kind: z.literal('error'), data: z.object({ message: z.string() }) }),
]);
export type Machine = z.infer<typeof summarySchema>;
export type Graph = z.infer<typeof graphSchema>;
export type Snapshot = z.infer<typeof snapshotSchema>;
export type Message = z.infer<typeof messageSchema>;
declare global { interface Window { GetParentResourceName?: () => string } }
export const isMock = !window.GetParentResourceName && import.meta.env.DEV;
export async function nui(action: string, data: unknown = {}) {
  if (isMock) return { ok: true };
  const resource = window.GetParentResourceName?.();
  if (!resource) return { ok: false };
  const response = await fetch(`https://${resource}/${action}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) });
  return response.json() as Promise<{ ok: boolean }>;
}
