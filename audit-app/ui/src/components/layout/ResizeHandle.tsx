import { useRef, useState, type KeyboardEvent, type PointerEvent } from 'react';
import { RESIZE_STEP } from '../../lib/layout';
import { cx } from '../common/primitives';

/**
 * Vertical splitter on one edge of a panel. `side` is the panel edge it sits on:
 * `right` (the sidebar grows when dragged right) or `left` (the run panel grows when
 * dragged left). Reports raw, unclamped widths; the caller clamps and stores them.
 */
export function ResizeHandle({
  side,
  value,
  min,
  max,
  label,
  onResize,
  onCommit,
  onReset,
}: {
  side: 'left' | 'right';
  value: number;
  min: number;
  max: number;
  label: string;
  onResize: (raw: number) => void;
  onCommit: () => void;
  onReset: () => void;
}) {
  const drag = useRef<{ startX: number; startValue: number; raw: number; frame: number | null } | null>(null);
  const [dragging, setDragging] = useState(false);
  const sign = side === 'right' ? 1 : -1;

  const finish = () => {
    const d = drag.current;
    if (!d) return;
    if (d.frame !== null) cancelAnimationFrame(d.frame);
    onResize(d.raw);
    drag.current = null;
    setDragging(false);
    document.documentElement.classList.remove('cw-resizing');
    onCommit();
  };

  const onPointerDown = (e: PointerEvent<HTMLDivElement>) => {
    if (e.button !== 0) return;
    // preventDefault stops text selection but also the default focus, so focus explicitly for arrow keys.
    e.preventDefault();
    e.currentTarget.focus();
    e.currentTarget.setPointerCapture(e.pointerId);
    drag.current = { startX: e.clientX, startValue: value, raw: value, frame: null };
    setDragging(true);
    document.documentElement.classList.add('cw-resizing');
  };

  const onPointerMove = (e: PointerEvent<HTMLDivElement>) => {
    const d = drag.current;
    if (!d) return;
    d.raw = d.startValue + sign * (e.clientX - d.startX);
    // One layout update per frame keeps dragging smooth with long lists.
    if (d.frame === null) {
      d.frame = requestAnimationFrame(() => {
        if (!drag.current) return;
        drag.current.frame = null;
        onResize(drag.current.raw);
      });
    }
  };

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    let next: number | null = null;
    const step = e.shiftKey ? RESIZE_STEP * 4 : RESIZE_STEP;
    if (e.key === 'ArrowRight') next = value + sign * step;
    else if (e.key === 'ArrowLeft') next = value - sign * step;
    else if (e.key === 'Home') next = min;
    else if (e.key === 'End') next = max;
    else if (e.key === 'Enter') {
      e.preventDefault();
      onReset();
      return;
    }
    if (next === null) return;
    e.preventDefault();
    onResize(next);
    onCommit();
  };

  return (
    <div
      role="separator"
      aria-orientation="vertical"
      aria-label={label}
      title={label}
      aria-valuenow={Math.round(value)}
      aria-valuemin={Math.round(min)}
      aria-valuemax={Math.round(Math.max(min, max))}
      tabIndex={0}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={finish}
      onPointerCancel={finish}
      onLostPointerCapture={finish}
      onDoubleClick={onReset}
      onKeyDown={onKeyDown}
      className={cx(
        'group absolute inset-y-0 z-20 flex w-2 cursor-col-resize touch-none justify-center outline-none',
        side === 'right' ? '-right-1' : '-left-1',
      )}
    >
      <span
        className={cx(
          'h-full w-px transition-colors',
          dragging ? 'bg-accent' : 'bg-transparent group-hover:bg-accent/60 group-focus-visible:bg-accent',
        )}
      />
    </div>
  );
}
