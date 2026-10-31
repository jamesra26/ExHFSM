import { graphSchema, messageSchema, snapshotSchema, type Message } from './schema';
const graph = graphSchema.parse({ graphVersion: 1, rootId: 'Incident', nodes: [
  { path: '/', id: 'Incident', label: 'Incident', kind: 'machine', initial: 'Patrol', needsExitTime: false },
  { path: '/Patrol', parentPath: '/', id: 'Patrol', label: 'Patrol', kind: 'state', needsExitTime: false },
  { path: '/Engage', parentPath: '/', id: 'Engage', label: 'Engage', kind: 'hybrid', initial: 'Pursue', needsExitTime: true },
  { path: '/Engage/Pursue', parentPath: '/Engage', id: 'Pursue', label: 'Pursue', kind: 'state', needsExitTime: false },
  { path: '/Engage/Secure', parentPath: '/Engage', id: 'Secure', label: 'Secure', kind: 'state', needsExitTime: true },
  { path: '/Return', parentPath: '/', id: 'Return', label: 'Return', kind: 'state', needsExitTime: false },
], transitions: [
  { machinePath: '/', id: 'detect', kind: 'trigger', from: 'Patrol', to: 'Engage', event: 'suspect_seen', priority: 0, forceInstantly: false, reenter: false, hasGuard: false },
  { machinePath: '/', id: 'finish', kind: 'trigger', from: 'Engage', to: 'Return', event: 'finish', priority: 0, forceInstantly: false, reenter: false, hasGuard: false },
  { machinePath: '/Engage', id: 'arrived', kind: 'poll', from: 'Pursue', to: 'Secure', priority: 0, forceInstantly: false, reenter: false, hasGuard: true },
  { machinePath: '/Engage', id: 'release', kind: 'poll', from: 'Secure', to: '$exit', priority: 0, forceInstantly: false, reenter: false, hasGuard: false },
] });
const snapshot = snapshotSchema.parse({ handle: 'mock-1', label: 'Incident · 024', owner: 'ExHFSMExample', side: 'client', status: 'running', snapshotVersion: 12, graphVersion: 1, tick: 38, nowMs: 3800,
  activePath: ['/Engage', '/Engage/Secure'], context: { secured: false },
  pending: [{ machinePath: '/', from: 'Engage', to: 'Return', transitionId: 'finish', requestedAtMs: 2100, warning: false, waiting: [{ statePath: '/Engage', ready: false }, { statePath: '/Engage/Secure', ready: false }] },
    { machinePath: '/Engage', from: 'Secure', to: '$exit', transitionId: 'release', requestedAtMs: 2900, warning: false, waiting: [{ statePath: '/Engage/Secure', ready: false }] }],
  trace: [{ sequence: 1, tick: 0, nowMs: 0, kind: 'enter', statePath: '/Patrol', reason: 'start' }, { sequence: 2, tick: 12, nowMs: 1200, kind: 'transition', transitionId: 'detect', statePath: '/' }, { sequence: 3, tick: 21, nowMs: 2100, kind: 'pending', statePath: '/Engage', transitionId: 'finish' }, { sequence: 4, tick: 29, nowMs: 2900, kind: 'enter', statePath: '/Engage/Secure' }],
});
export function mockMessages(): Message[] {
  return [ { type: 'ExHFSM', kind: 'opened', data: {} }, { type: 'ExHFSM', kind: 'list', data: [snapshot] },
    { type: 'ExHFSM', kind: 'graph', data: graph }, { type: 'ExHFSM', kind: 'snapshot', data: snapshot } ].map(x => messageSchema.parse(x));
}
