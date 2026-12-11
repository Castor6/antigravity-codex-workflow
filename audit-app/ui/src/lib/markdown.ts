/**
 * Minimal escape-first Markdown renderer (ported from the legacy audit viewer).
 * Every text fragment is HTML-escaped before markup is added, and only http(s)
 * links are emitted (as `data-href` anchors that the UI routes through the host).
 */

function esc(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

function inlineMd(input: string): string {
  const codes: string[] = [];
  let s = input.replace(/`([^`]+)`/g, (_, c: string) => {
    codes.push(c);
    return `\u0001${codes.length - 1}\u0001`;
  });
  s = esc(s);
  s = s.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
  s = s.replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g, (_, txt: string, url: string) => {
    return `<a href="${url}" data-href="${url}" target="_blank" rel="noopener noreferrer">${txt}</a>`;
  });
  return s.replace(/\u0001(\d+)\u0001/g, (_, i: string) => `<code>${esc(codes[Number(i)])}</code>`);
}

function splitTableRow(row: string): string[] {
  let s = row.trim();
  if (s.startsWith('|')) s = s.slice(1);
  if (s.length > 0 && s.endsWith('|') && (s.length < 2 || s.charAt(s.length - 2) !== '\\')) s = s.slice(0, -1);
  const out: string[] = [];
  let cur = '';
  let inCode = false;
  for (let i = 0; i < s.length; i += 1) {
    const ch = s.charAt(i);
    if (ch === '\\' && !inCode && i + 1 < s.length && s.charAt(i + 1) === '|') {
      cur += '|';
      i += 1;
      continue;
    }
    if (ch === '`') {
      inCode = !inCode;
      cur += ch;
      continue;
    }
    if (ch === '|' && !inCode) {
      out.push(cur.trim());
      cur = '';
      continue;
    }
    cur += ch;
  }
  out.push(cur.trim());
  return out;
}

function isTableSep(row: string, expectedCols: number): boolean {
  const trimmed = row.trim();
  if (!trimmed || !trimmed.includes('-') || !/^[\s:|-]+$/.test(trimmed)) return false;
  const parts = splitTableRow(trimmed);
  if (parts.length !== expectedCols) return false;
  if (expectedCols === 1 && !trimmed.includes('|')) return false;
  return parts.every((p) => /^:?-{1,}:?$/.test(p));
}

export function renderMarkdown(src: string): string {
  const lines = src.replace(/\r\n?/g, '\n').split('\n');
  const out: string[] = [];
  let para: string[] = [];
  let list: { tag: 'ul' | 'ol'; items: string[] } | null = null;
  const flushPara = () => {
    if (para.length) {
      out.push(`<p>${para.map(inlineMd).join('<br>')}</p>`);
      para = [];
    }
  };
  const flushList = () => {
    if (list) {
      out.push(`<${list.tag}>${list.items.map((it) => `<li>${inlineMd(it)}</li>`).join('')}</${list.tag}>`);
      list = null;
    }
  };
  let i = 0;
  while (i < lines.length) {
    const ln = lines[i];
    let m: RegExpMatchArray | null;
    if ((m = ln.match(/^\s*(```|~~~)(.*)$/))) {
      flushPara();
      flushList();
      const fence = m[1];
      const buf: string[] = [];
      i += 1;
      while (i < lines.length && !lines[i].trim().startsWith(fence)) {
        buf.push(lines[i]);
        i += 1;
      }
      out.push(`<pre><code>${esc(buf.join('\n'))}</code></pre>`);
      i += 1;
      continue;
    }
    if (/^\s*$/.test(ln)) {
      flushPara();
      flushList();
      i += 1;
      continue;
    }
    if ((m = ln.match(/^(#{1,6})\s+(.*)$/))) {
      flushPara();
      flushList();
      out.push(`<h${m[1].length}>${inlineMd(m[2])}</h${m[1].length}>`);
      i += 1;
      continue;
    }
    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(ln)) {
      flushPara();
      flushList();
      out.push('<hr>');
      i += 1;
      continue;
    }
    if ((m = ln.match(/^\s*>\s?(.*)$/))) {
      flushPara();
      flushList();
      out.push(`<blockquote>${inlineMd(m[1])}</blockquote>`);
      i += 1;
      continue;
    }
    if (ln.includes('|') && i + 1 < lines.length && isTableSep(lines[i + 1], splitTableRow(ln).length)) {
      flushPara();
      flushList();
      const head = splitTableRow(ln);
      const aligns = splitTableRow(lines[i + 1]).map((sep) => {
        const l = sep.startsWith(':');
        const r = sep.endsWith(':');
        return l && r ? ' style="text-align:center"' : r ? ' style="text-align:right"' : '';
      });
      let tb = `<div class="md-table-wrap"><table><thead><tr>${head
        .map((c, ci) => `<th${aligns[ci] || ''}>${inlineMd(c)}</th>`)
        .join('')}</tr></thead><tbody>`;
      i += 2;
      while (i < lines.length && lines[i].trim() !== '' && lines[i].includes('|') && !/^\s*(```|~~~|#{1,6}\s)/.test(lines[i])) {
        const cells = splitTableRow(lines[i]);
        tb += `<tr>${head.map((_, ci) => `<td${aligns[ci] || ''}>${inlineMd(cells[ci] || '')}</td>`).join('')}</tr>`;
        i += 1;
      }
      out.push(`${tb}</tbody></table></div>`);
      continue;
    }
    if ((m = ln.match(/^\s*([-*+]|\d+[.)])\s+(.*)$/))) {
      flushPara();
      const tag = /\d/.test(m[1]) ? 'ol' : 'ul';
      if (!list || list.tag !== tag) {
        flushList();
        list = { tag, items: [] };
      }
      list.items.push(m[2]);
      i += 1;
      continue;
    }
    if (list && /^\s{2,}\S/.test(ln)) {
      const items: string[] = (list as { items: string[] }).items;
      items[items.length - 1] += ` ${ln.trim()}`;
      i += 1;
      continue;
    }
    flushList();
    para.push(ln);
    i += 1;
  }
  flushPara();
  flushList();
  return out.join('');
}
