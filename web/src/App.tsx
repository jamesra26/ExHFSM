import { useEffect, useState } from 'react';
import { GraphView } from './GraphView';
import { isMock, messageSchema, nui, type Graph, type Machine, type Message, type Snapshot } from './schema';
import { mockMessages } from './mock';

export default function App() {
  const [open, setOpen] = useState(false);
  const [machines, setMachines] = useState<Machine[]>([]);
  const [selected, setSelected] = useState('');
  const [graph, setGraph] = useState<Graph>();
  const [snapshot, setSnapshot] = useState<Snapshot>();
  const [owner, setOwner] = useState('');
  const [notice, setNotice] = useState('');
  const [receivedAt, setReceivedAt] = useState(0);
  const [clock, setClock] = useState(0);
  useEffect(() => {
    function apply(message: Message) {
      switch (message.kind) {
        case 'opened': setOpen(true); setNotice(''); break;
        case 'closed': setOpen(false); setGraph(undefined); setSnapshot(undefined); setMachines([]); setSelected(''); break;
        case 'list': setMachines(message.data); break;
        case 'graph': setGraph(message.data); break;
        case 'snapshot': setSnapshot(message.data); setSelected(message.data.handle); setReceivedAt(performance.now()); setClock(performance.now()); break;
        case 'removed': setGraph(undefined); setSnapshot(undefined); setSelected(''); setNotice('实例已销毁'); break;
        case 'error': setNotice(message.data.message); break;
      }
    }
    const listener = (event: MessageEvent) => { const parsed = messageSchema.safeParse(event.data); if (parsed.success) apply(parsed.data); };
    window.addEventListener('message', listener);
    const mockTimer = isMock ? window.setTimeout(() => mockMessages().forEach(apply), 0) : undefined;
    return () => { window.removeEventListener('message', listener); window.clearTimeout(mockTimer); };
  }, []);
  useEffect(() => {
    if (!open) return;
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') { void nui('close'); setOpen(false); } };
    window.addEventListener('keydown', key);
    const timer = window.setInterval(() => setClock(performance.now()), 200);
    return () => { window.removeEventListener('keydown', key); window.clearInterval(timer); };
  }, [open]);
  if (!open) return null;
  const elapsed = snapshot ? snapshot.nowMs + (snapshot.status === 'running' ? Math.max(0, clock - receivedAt) : 0) : 0;
  async function select(machine: Machine) {
    setSelected(machine.handle); setGraph(undefined); setSnapshot(undefined); setNotice('');
    try { const result = await nui('select', { handle: machine.handle, side: machine.side }); if (!result.ok) setNotice('无法订阅此实例'); }
    catch { setNotice('连接失败'); }
    if (isMock) for (const message of mockMessages()) window.postMessage(message, '*');
  }
  async function copy() {
    if (!snapshot) return;
    const text = JSON.stringify(snapshot, null, 2);
    try {
      if (navigator.clipboard?.writeText) await navigator.clipboard.writeText(text);
      else { const input = document.createElement('textarea'); input.value = text; document.body.append(input); input.select(); const ok = document.execCommand('copy'); input.remove(); if (!ok) throw new Error(); }
      setNotice('已复制脱敏快照');
    } catch { setNotice('复制失败，请检查剪贴板权限'); }
  }
  return <main className="inspector">
    <header><div className="brand">EX<span>HFSM</span></div><div className="title">状态机观察器 <span>只读调试{isMock ? ' · MOCK' : ''}</span></div><button className="close" onClick={() => { void nui('close'); setOpen(false); }}>关闭 <kbd>ESC</kbd></button></header>
    <div className="workspace"><aside className="sidebar"><div className="section-label">实例 <span>{machines.length}</span></div><label className="filter">资源筛选<input placeholder="输入 owner…" value={owner} onChange={e => setOwner(e.target.value)}/></label><div className="machine-list">{machines.filter(m => m.owner.toLowerCase().includes(owner.toLowerCase())).map(m => <button key={m.handle} className={`machine-item ${selected === m.handle ? 'selected' : ''}`} onClick={() => void select(m)}><div><i className={`dot ${m.status}`}/><strong>{m.label}</strong></div><span>{m.owner}</span><small>{m.side.toUpperCase()} · {m.status}</small></button>)}{!machines.length && <p className="empty">当前没有状态机实例</p>}</div><div className="sidebar-foot">独立端侧 · 按变化更新</div></aside>
      <section className="center"><div className="machine-heading"><div><span className="eyebrow">ACTIVE MACHINE</span><h1>{snapshot?.label || '选择一个实例'}</h1></div><span className={`status ${snapshot?.status || ''}`}>{snapshot?.status || '未选择'}</span></div><div className="path"><span>活动路径</span><code>{snapshot?.activePath.join(' → ') || '—'}</code></div>{graph ? <GraphView key={selected} graph={graph} snapshot={snapshot}/> : <div className="graph-empty"><div>⌘</div><p>{selected ? '正在加载状态图…' : '从左侧选择状态机，查看层级与运行轨迹'}</p></div>}<footer role="status">{notice || '观察器不会触发转移或修改业务数据。'}</footer></section>
      <aside className="details"><div className="section-label">运行详情<button disabled={!snapshot} onClick={() => void copy()}>复制快照</button></div><div className="metrics"><div><span>TICK</span><strong>{snapshot?.tick ?? '—'}</strong></div><div><span>逻辑时间</span><strong>{snapshot ? `${(snapshot.nowMs / 1000).toFixed(1)} s` : '—'}</strong></div></div><section><h2>等待退出 <span>{snapshot?.pending.length || 0}</span></h2>{snapshot?.pending.map(p => <div className={`pending-card ${p.warning ? 'warning' : ''}`} key={p.machinePath}><div><code>{p.from} → {p.to}</code><b>≈ {Math.max(0, (elapsed - p.requestedAtMs) / 1000).toFixed(1)} s</b></div><small>{p.machinePath} · {p.transitionId}</small>{p.waiting.map(w => <p key={w.statePath}><i className={`dot ${w.ready ? 'active' : 'pending'}`}/>{w.statePath}<span>{w.ready ? '就绪' : '等待'}</span></p>)}</div>)}{!snapshot?.pending.length && <p className="muted">没有待处理转移</p>}</section><section><h2>最近异常</h2>{snapshot?.lastError ? <div className="error"><b>{snapshot.lastError.code}</b><p>{snapshot.lastError.statePath} · {snapshot.lastError.phase}</p><small>{snapshot.lastError.message}</small></div> : <p className="muted">无异常记录</p>}</section><section><h2>允许显示的数据</h2><pre>{JSON.stringify(snapshot?.context || {}, null, 2)}</pre></section><section className="trace"><h2>运行轨迹 <span>{snapshot?.trace.length || 0}</span></h2>{snapshot?.trace.slice().reverse().map(t => <div className="trace-row" key={t.sequence}><small>{t.nowMs} ms</small><div><b>{t.kind}</b><code>{t.statePath || t.transitionId || t.reason}</code></div><span>#{t.tick}</span></div>)}</section></aside>
    </div>
  </main>;
}
