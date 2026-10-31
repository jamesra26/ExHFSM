import { useEffect, useMemo, useRef, useState } from 'react';
import type { Graph, Snapshot } from './schema';
type Box = { node: Graph['nodes'][number]; x: number; y: number; w: number; h: number };
function layout(graph: Graph, collapsed: Set<string>) {
  const boxes = new Map<string, Box>();
  const children = (path: string) => graph.nodes.filter(n => n.parentPath === path);
  function measure(node: Graph['nodes'][number]): { w: number; h: number } {
    const descendants = collapsed.has(node.path) ? [] : children(node.path);
    if (!descendants.length) return { w: 250, h: 76 };
    const sizes = descendants.map(measure);
    return { w: Math.max(...sizes.map(s => s.w)) + 140, h: 76 + sizes.reduce((sum, s) => sum + s.h + 20, 0) };
  }
  function place(node: Graph['nodes'][number], x: number, y: number) {
    const size = measure(node); boxes.set(node.path, { node, x, y, ...size });
    let nextY = y + 66;
    if (!collapsed.has(node.path)) for (const child of children(node.path)) {
      place(child, x + 24, nextY); nextY += measure(child).h + 20;
    }
  }
  const root = graph.nodes.find(n => n.path === '/');
  if (root) place(root, 24, 24);
  return boxes;
}
export function GraphView({ graph, snapshot }: { graph: Graph; snapshot?: Snapshot }) {
  const [collapsed, setCollapsed] = useState(new Set<string>());
  const [zoom, setZoom] = useState(0.8);
  const [pan, setPan] = useState({ x: 30, y: 20 });
  const [density, setDensity] = useState(() => parseFloat(getComputedStyle(document.documentElement).fontSize) / 16);
  useEffect(() => {
    const resize = () => setDensity(parseFloat(getComputedStyle(document.documentElement).fontSize) / 16);
    window.addEventListener('resize', resize);
    return () => window.removeEventListener('resize', resize);
  }, []);
  const drag = useRef<{ x: number; y: number; px: number; py: number } | null>(null);
  const boxes = useMemo(() => layout(graph, collapsed), [graph, collapsed]);
  const active = new Set(snapshot?.activePath);
  const pending = new Set(snapshot?.pending.map(p => `${p.machinePath}:${p.transitionId}`));
  const transitions = [...graph.transitions, ...(snapshot?.pending.filter(p => p.transitionId === '$request').map(p => ({
    machinePath: p.machinePath, id: p.transitionId, from: p.from, to: p.to, kind: 'poll' as const,
    priority: 0, forceInstantly: false, reenter: false, hasGuard: false, event: undefined,
  })) || [])];
  const childPath = (parent: string, id: string) => `${parent === '/' ? '' : parent}/${id}`;
  return <div className="graph-area">
    <div className="graph-tools"><span><i className="dot active"/> 活动 <i className="dot pending"/> 等待退出</span><div><button onClick={() => { setZoom(0.8); setPan({ x: 30, y: 20 }); }}>复位</button><button aria-label="缩小" onClick={() => setZoom(z => Math.max(.1, z - .1))}>−</button><output>{Math.round(zoom * 100)}%</output><button aria-label="放大" onClick={() => setZoom(z => Math.min(2, z + .1))}>+</button></div></div>
    <svg className="graph" aria-label="层级状态图，可拖动平移" onPointerDown={e => {
      if (e.button !== 0) return; e.currentTarget.setPointerCapture(e.pointerId); drag.current = { x: e.clientX, y: e.clientY, px: pan.x, py: pan.y };
    }} onPointerMove={e => { if (drag.current) setPan({ x: drag.current.px + e.clientX - drag.current.x, y: drag.current.py + e.clientY - drag.current.y }); }} onPointerUp={() => { drag.current = null; }} onPointerCancel={() => { drag.current = null; }} onWheel={e => setZoom(z => Math.min(2, Math.max(.1, z - Math.sign(e.deltaY) * .05)))}>
      <defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" fill="context-stroke"/></marker></defs>
      <g transform={`translate(${pan.x} ${pan.y}) scale(${zoom * density})`}>
        {[...boxes.values()].map(({ node, x, y, w, h }) => <g key={node.path} className={`node ${node.kind} ${active.has(node.path) ? 'is-active' : ''}`}>
          <rect x={x} y={y} width={w} height={h} rx="12"/>
          <text x={x + 18} y={y + 29} className="node-title">{node.label.length > 24 ? `${node.label.slice(0, 24)}…` : node.label}</text>
          <text x={x + 18} y={y + 50} className="node-meta">{node.kind.toUpperCase()}{node.needsExitTime ? ' · EXIT GATE' : ''}</text>
          <title>{node.path} · {node.label}{node.initial ? ` · initial: ${node.initial}` : ''}</title>
          {node.kind !== 'state' && <g role="button" tabIndex={0} aria-label={`展开或折叠 ${node.label}`} className="collapse" onPointerDown={e => e.stopPropagation()} onClick={() => setCollapsed(old => { const next = new Set(old); if (next.has(node.path)) next.delete(node.path); else next.add(node.path); return next; })} onKeyDown={e => { if (e.key === 'Enter') setCollapsed(old => { const next = new Set(old); if (next.has(node.path)) next.delete(node.path); else next.add(node.path); return next; }); }}><rect x={x + w - 40} y={y + 12} width="26" height="26" rx="6"/><text x={x + w - 27} y={y + 30} textAnchor="middle">{collapsed.has(node.path) ? '+' : '−'}</text></g>}
        </g>)}
        {transitions.map((t, index) => {
          const parent = boxes.get(t.machinePath);
          if (!parent || collapsed.has(t.machinePath)) return null;
          const from = t.from === '*' ? parent : boxes.get(childPath(t.machinePath, t.from));
          const to = t.to === '$exit' ? parent : boxes.get(childPath(t.machinePath, t.to));
          if (!from || !to) return null;
          const sy = t.from === '*' ? parent.y + 54 : from.y + 36;
          const ey = t.to === '$exit' ? parent.y + 52 : to.y + 36;
          const sx = t.from === '*' ? parent.x + parent.w - 70 : from.x + from.w;
          const ex = t.to === '$exit' ? parent.x + parent.w - 55 : to.x + to.w;
          const rail = parent.x + parent.w - 32 - (index % 5) * 9;
          const d = from === to && t.to !== '$exit' ? `M ${sx} ${sy} c 65 -50 65 50 0 15` : `M ${sx} ${sy} H ${rail} V ${ey} H ${ex}`;
          return <g key={`${t.machinePath}:${t.id}`} className={`edge ${pending.has(`${t.machinePath}:${t.id}`) ? 'is-pending' : ''}`}><path d={d} markerEnd="url(#arrow)"/><title>{t.id} · {t.from} → {t.to} · {t.event || 'poll'} · priority {t.priority}{t.hasGuard ? ' · guard' : ''}{t.forceInstantly ? ' · force' : ''}</title>{t.from === '*' && <circle cx={sx} cy={sy} r="5"/>}{t.to === '$exit' && <text x={ex - 2} y={ey - 10} textAnchor="end">$exit</text>}</g>;
        })}
      </g>
    </svg><div className="graph-caption">拖动平移 · 滚轮缩放 · 点击 − 折叠子机 · 悬停查看转移</div>
  </div>;
}
