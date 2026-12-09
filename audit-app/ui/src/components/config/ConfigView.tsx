import { AlertTriangle, Info, RotateCcw, Save } from 'lucide-react';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type {
  WorkerConfigChange,
  WorkerConfigScene,
  WorkerConfigSnapshot,
  WorkerSceneConfig,
} from '../../../../shared/types';
import { AUDIT_MODES, AUDIT_RAW_LOG_MODES, MODEL_SLUG_RE, WORKER_CONFIG_SCENES, resolveEffective, type EffectiveSource } from '../../../../shared/worker-config';
import { ConfigConflictError, type AuditDataSource } from '../../lib/adapter';
import { formatTokens } from '../../lib/format';
import { useI18n, type I18nKey } from '../../lib/i18n';
import type { Run } from '../../lib/model';
import { Button, Chip, cx, EmptyState, Spinner } from '../common/primitives';
import { useToast } from '../common/Toast';

type SceneDraft = Record<WorkerConfigScene, WorkerSceneConfig>;
interface AuditDraft {
  mode: string;
  raw_log: string;
  retention_days: string;
}

const CUSTOM = '\u0000custom';

const SOURCE_KEY: Record<EffectiveSource, I18nKey> = {
  scene: 'config_source_scene',
  default: 'config_source_default',
  builtin: 'config_source_builtin',
  codex: 'config_source_codex',
  none: 'config_source_none',
};

function cloneScenes(s: SceneDraft): SceneDraft {
  const out = {} as SceneDraft;
  for (const k of WORKER_CONFIG_SCENES) out[k] = { ...s[k] };
  return out;
}

function diff(snapshot: WorkerConfigSnapshot, scenes: SceneDraft, audit: AuditDraft): WorkerConfigChange[] {
  const changes: WorkerConfigChange[] = [];
  for (const scene of WORKER_CONFIG_SCENES) {
    for (const key of ['model', 'effort'] as const) {
      if (scenes[scene][key] !== snapshot.scenes[scene][key]) changes.push({ section: scene, key, value: scenes[scene][key] });
    }
  }
  for (const key of ['mode', 'raw_log', 'retention_days'] as const) {
    if (audit[key] !== snapshot.audit[key]) changes.push({ section: 'audit', key, value: audit[key] });
  }
  return changes;
}

interface SceneUsage {
  runs: number;
  tokens: number;
  models: { model: string; runs: number }[];
}

function usageByScene(runs: Run[], now: number): Record<string, SceneUsage> {
  const cutoff = now - 30 * 86_400_000;
  const out: Record<string, { runs: number; tokens: number; models: Map<string, number> }> = {};
  for (const run of runs) {
    if ((run.startTs ?? 0) < cutoff) continue;
    const key = run.scene || 'default';
    const u = (out[key] ??= { runs: 0, tokens: 0, models: new Map() });
    u.runs += 1;
    u.tokens += run.tokenDelta;
    if (run.model) u.models.set(run.model, (u.models.get(run.model) ?? 0) + 1);
  }
  const result: Record<string, SceneUsage> = {};
  for (const [k, u] of Object.entries(out)) {
    result[k] = {
      runs: u.runs,
      tokens: u.tokens,
      models: [...u.models.entries()].map(([model, n]) => ({ model, runs: n })).sort((a, b) => b.runs - a.runs),
    };
  }
  return result;
}

function ModelPicker({
  value,
  options,
  disabled,
  onChange,
}: {
  value: string;
  options: { value: string; label: string }[];
  disabled: boolean;
  onChange: (v: string) => void;
}) {
  const { t } = useI18n();
  const known = value === '' || options.some((o) => o.value === value);
  const [custom, setCustom] = useState(!known);
  useEffect(() => {
    if (!known) setCustom(true);
  }, [known]);
  const invalid = value !== '' && !MODEL_SLUG_RE.test(value);
  return (
    <div className="flex min-w-0 flex-col gap-1">
      <select
        aria-label={t('config_model')}
        disabled={disabled}
        value={custom ? CUSTOM : value}
        onChange={(e) => {
          if (e.target.value === CUSTOM) {
            setCustom(true);
          } else {
            setCustom(false);
            onChange(e.target.value);
          }
        }}
        className="h-7 w-full min-w-0 rounded-md border border-line bg-surface px-1.5 text-xs text-ink outline-none focus:border-accent disabled:opacity-60"
      >
        <option value="">{t('config_inherit')}</option>
        {options.map((o) => (
          <option key={o.value} value={o.value}>
            {o.label}
          </option>
        ))}
        <option value={CUSTOM}>{t('config_custom')}</option>
      </select>
      {custom && (
        <input
          aria-label={t('config_custom_placeholder')}
          disabled={disabled}
          value={value}
          placeholder={t('config_custom_placeholder')}
          spellCheck={false}
          onChange={(e) => onChange(e.target.value.trim())}
          className={cx(
            'h-7 w-full min-w-0 rounded-md border bg-surface px-1.5 font-mono text-xs text-ink outline-none focus:border-accent',
            invalid ? 'border-err' : 'border-line',
          )}
        />
      )}
    </div>
  );
}

export function ConfigView({ source, runs, now }: { source: AuditDataSource | null; runs: Run[]; now: number }) {
  const { t } = useI18n();
  const toast = useToast();
  const [snapshot, setSnapshot] = useState<WorkerConfigSnapshot | null>(null);
  const [scenes, setScenes] = useState<SceneDraft | null>(null);
  const [audit, setAudit] = useState<AuditDraft | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const load = useCallback(
    async (opts: { keepDraft: boolean }) => {
      if (!source) return;
      try {
        const snap = await source.getConfig();
        setSnapshot(snap);
        setError(null);
        if (!opts.keepDraft) {
          setScenes(cloneScenes(snap.scenes));
          setAudit({ mode: snap.audit.mode, raw_log: snap.audit.raw_log, retention_days: snap.audit.retention_days });
        }
      } catch (err) {
        setError(err instanceof Error ? err.message : String(err));
      }
    },
    [source],
  );

  const changes = useMemo(
    () => (snapshot && scenes && audit ? diff(snapshot, scenes, audit) : []),
    [audit, scenes, snapshot],
  );
  const dirty = changes.length > 0;

  useEffect(() => {
    void load({ keepDraft: false });
  }, [load]);

  // Detect edits made elsewhere when the view regains focus (no polling).
  useEffect(() => {
    const onFocus = () => void load({ keepDraft: true });
    window.addEventListener('focus', onFocus);
    return () => window.removeEventListener('focus', onFocus);
  }, [load]);

  // When the file changed underneath an untouched form, show the new values (react to new snapshots only).
  const dirtyRef = useRef(dirty);
  dirtyRef.current = dirty;
  useEffect(() => {
    if (!snapshot || dirtyRef.current) return;
    setScenes(cloneScenes(snapshot.scenes));
    setAudit({ mode: snapshot.audit.mode, raw_log: snapshot.audit.raw_log, retention_days: snapshot.audit.retention_days });
  }, [snapshot]);

  const usage = useMemo(() => usageByScene(runs, now), [now, runs]);

  const modelOptions = useMemo(() => {
    const opts: { value: string; label: string }[] = [];
    const seen = new Set<string>();
    for (const m of snapshot?.models ?? []) {
      seen.add(m.slug);
      opts.push({ value: m.slug, label: m.display_name && m.display_name !== m.slug ? `${m.display_name} (${m.slug})` : m.slug });
    }
    const used = new Set(runs.map((r) => r.model).filter(Boolean));
    for (const slug of [...used].sort()) {
      if (!seen.has(slug) && MODEL_SLUG_RE.test(slug)) {
        seen.add(slug);
        opts.push({ value: slug, label: slug });
      }
    }
    return opts;
  }, [runs, snapshot?.models]);

  if (!source) return null;
  if (error && !snapshot) {
    return <EmptyState title={t('load_error', { msg: error })} />;
  }
  if (!snapshot || !scenes || !audit) {
    return (
      <EmptyState title={t('loading')}>
        <Spinner />
      </EmptyState>
    );
  }

  const readOnly = !snapshot.writable;
  const codexDefaults = { model: snapshot.codex_defaults.model, effort: snapshot.codex_defaults.effort };
  const invalidModel = WORKER_CONFIG_SCENES.some((s) => scenes[s].model !== '' && !MODEL_SLUG_RE.test(scenes[s].model));
  const invalidRetention = audit.retention_days !== '' && !/^(0|[1-9][0-9]{0,5})$/.test(audit.retention_days);

  const effortOptions = (scene: WorkerConfigScene) => {
    const eff = resolveEffective(scenes, scene, codexDefaults);
    const model = snapshot.models.find((m) => m.slug === eff.model.value);
    const list = model && model.efforts.length ? model.efforts : snapshot.allowed_efforts;
    const current = scenes[scene].effort;
    return current && !list.includes(current) ? [...list, current] : list;
  };

  const setScene = (scene: WorkerConfigScene, patch: Partial<WorkerSceneConfig>) => {
    setNotice(null);
    setScenes((prev) => (prev ? { ...prev, [scene]: { ...prev[scene], ...patch } } : prev));
  };

  const onSave = async () => {
    if (!dirty || saving || readOnly) return;
    setSaving(true);
    setNotice(null);
    try {
      const next = await source.saveConfig({ base_etag: snapshot.etag, changes });
      setSnapshot(next);
      setScenes(cloneScenes(next.scenes));
      setAudit({ mode: next.audit.mode, raw_log: next.audit.raw_log, retention_days: next.audit.retention_days });
      toast(t('config_saved'));
    } catch (err) {
      if (err instanceof ConfigConflictError) {
        setNotice(t('config_conflict'));
        await load({ keepDraft: true });
      } else {
        setNotice(t('config_error', { msg: err instanceof Error ? err.message : String(err) }));
      }
    } finally {
      setSaving(false);
    }
  };

  const onDiscard = () => {
    setScenes(cloneScenes(snapshot.scenes));
    setAudit({ mode: snapshot.audit.mode, raw_log: snapshot.audit.raw_log, retention_days: snapshot.audit.retention_days });
    setNotice(null);
  };

  return (
    <div className="flex min-h-0 flex-1 flex-col">
      <div className="min-h-0 flex-1 overflow-y-auto px-3 pt-3 pb-4">
        <div className="mx-auto flex max-w-[960px] flex-col gap-3">
          <div className="flex flex-col gap-1">
            <h2 className="text-[14px] font-semibold text-ink">{t('config_title')}</h2>
            <p className="text-[12px] text-ink-muted">{t('config_subtitle')}</p>
            <div className="flex min-w-0 flex-wrap items-center gap-1.5 text-[11px] text-ink-subtle">
              <span>{t('config_path')}</span>
              <code className="min-w-0 truncate font-mono text-ink-muted" title={snapshot.path}>
                {snapshot.path || '—'}
              </code>
              {!snapshot.exists && !snapshot.disabled && <Chip>{t('config_missing')}</Chip>}
            </div>
          </div>

          {snapshot.disabled && (
            <div className="flex items-start gap-2 rounded-md bg-warn-soft px-2.5 py-2 text-[12px] text-warn">
              <AlertTriangle className="mt-0.5 size-3.5 shrink-0" />
              {t('config_disabled')}
            </div>
          )}
          {notice && (
            <div className="flex items-start gap-2 rounded-md bg-err-soft px-2.5 py-2 text-[12px] text-err">
              <AlertTriangle className="mt-0.5 size-3.5 shrink-0" />
              {notice}
            </div>
          )}

          <div className="grid grid-cols-[repeat(auto-fill,minmax(280px,1fr))] gap-2">
            {WORKER_CONFIG_SCENES.map((scene) => {
              const eff = resolveEffective(scenes, scene, codexDefaults);
              const u = usage[scene];
              const changed = changes.some((c) => c.section === scene);
              return (
                <section
                  key={scene}
                  className={cx('flex min-w-0 flex-col gap-2 rounded-lg border p-3', changed ? 'border-accent/50' : 'border-line-subtle')}
                >
                  <div className="flex min-w-0 items-center gap-2">
                    <span className="font-mono text-[12.5px] font-medium text-ink">{scene === 'default' ? '[default]' : scene}</span>
                    {scene === 'default' && <span className="truncate text-[11px] text-ink-subtle">{t('config_scene_default')}</span>}
                    {scene === 'review.l3' && <Chip tone="err">Frontier</Chip>}
                    <div className="flex-1" />
                    {scene !== 'default' && snapshot.builtin_effort[scene] && (
                      <span className="shrink-0 text-[10.5px] whitespace-nowrap text-ink-subtle">
                        {t('config_source_builtin')} · {snapshot.builtin_effort[scene]}
                      </span>
                    )}
                  </div>
                  <div className="grid grid-cols-[minmax(0,1.6fr)_minmax(0,1fr)] gap-1.5">
                    <ModelPicker
                      value={scenes[scene].model}
                      options={modelOptions}
                      disabled={readOnly}
                      onChange={(model) => setScene(scene, { model })}
                    />
                    <select
                      aria-label={t('config_effort')}
                      disabled={readOnly}
                      value={scenes[scene].effort}
                      onChange={(e) => setScene(scene, { effort: e.target.value })}
                      className="h-7 w-full min-w-0 rounded-md border border-line bg-surface px-1.5 text-xs text-ink outline-none focus:border-accent disabled:opacity-60"
                    >
                      <option value="">{t('config_inherit')}</option>
                      {effortOptions(scene).map((e) => (
                        <option key={e} value={e}>
                          {e}
                        </option>
                      ))}
                    </select>
                  </div>
                  <div className="flex min-w-0 flex-wrap items-center gap-x-1.5 gap-y-0.5 text-[11px]">
                    <span className="text-ink-subtle">{t('config_effective')}</span>
                    <span className="min-w-0 truncate font-mono text-ink">{eff.model.value || '—'}</span>
                    <span className="text-ink-subtle">({t(SOURCE_KEY[eff.model.source])})</span>
                    <span className="text-ink-subtle">·</span>
                    <span className="font-mono text-ink">{eff.effort.value || '—'}</span>
                    <span className="text-ink-subtle">({t(SOURCE_KEY[eff.effort.source])})</span>
                  </div>
                  <div className="flex min-w-0 items-center gap-1.5 text-[11px] text-ink-subtle">
                    <span className="shrink-0 whitespace-nowrap">{t('config_usage_30d')}</span>
                    {u ? (
                      <>
                        <span className="tabular shrink-0 whitespace-nowrap text-ink-muted">{t('config_runs_n', { n: u.runs })}</span>
                        <span className="tabular shrink-0 whitespace-nowrap">{formatTokens(u.tokens)}</span>
                        <span className="min-w-0 truncate font-mono" title={u.models.map((m) => `${m.model} ×${m.runs}`).join(', ')}>
                          {u.models
                            .slice(0, 2)
                            .map((m) => m.model)
                            .join(', ')}
                        </span>
                      </>
                    ) : (
                      <span>—</span>
                    )}
                  </div>
                  {scene === 'review.l3' && <p className="text-[11px] text-ink-subtle">{t('config_l3_note')}</p>}
                </section>
              );
            })}
          </div>

          <section className="flex flex-col gap-2 rounded-lg border border-line-subtle p-3">
            <h3 className="font-mono text-[12.5px] font-medium text-ink">[audit] · {t('config_audit')}</h3>
            <div className="grid grid-cols-[repeat(auto-fill,minmax(180px,1fr))] gap-2 text-[11.5px]">
              <label className="flex flex-col gap-1 text-ink-muted">
                {t('config_audit_mode')}
                <select
                  disabled={readOnly}
                  value={audit.mode}
                  onChange={(e) => setAudit({ ...audit, mode: e.target.value })}
                  className="h-7 rounded-md border border-line bg-surface px-1.5 text-xs text-ink disabled:opacity-60"
                >
                  <option value="">{t('config_inherit')} (full)</option>
                  {AUDIT_MODES.map((m) => (
                    <option key={m} value={m}>
                      {m}
                    </option>
                  ))}
                </select>
              </label>
              <label className="flex flex-col gap-1 text-ink-muted">
                {t('config_audit_raw_log')}
                <select
                  disabled={readOnly}
                  value={audit.raw_log}
                  onChange={(e) => setAudit({ ...audit, raw_log: e.target.value })}
                  className="h-7 rounded-md border border-line bg-surface px-1.5 text-xs text-ink disabled:opacity-60"
                >
                  <option value="">{t('config_inherit')} (on-error)</option>
                  {AUDIT_RAW_LOG_MODES.map((m) => (
                    <option key={m} value={m}>
                      {m}
                    </option>
                  ))}
                </select>
              </label>
              <label className="flex flex-col gap-1 text-ink-muted">
                {t('config_audit_retention')}
                <input
                  disabled={readOnly}
                  inputMode="numeric"
                  value={audit.retention_days}
                  onChange={(e) => setAudit({ ...audit, retention_days: e.target.value.trim() })}
                  className={cx(
                    'h-7 rounded-md border bg-surface px-1.5 text-xs text-ink disabled:opacity-60',
                    invalidRetention ? 'border-err' : 'border-line',
                  )}
                />
              </label>
              <div className="flex min-w-0 flex-col gap-1 text-ink-muted">
                {t('config_audit_dir')}
                <code className="flex h-7 min-w-0 items-center truncate rounded-md bg-surface-muted px-1.5 font-mono text-xs text-ink-muted">
                  {snapshot.audit.dir || '~/.codex-worker'}
                </code>
              </div>
            </div>
          </section>

          <div className="flex flex-col gap-1.5 text-[11.5px] text-ink-subtle">
            <p className="flex items-start gap-1.5">
              <Info className="mt-0.5 size-3.5 shrink-0" />
              {t('config_env_note')}
            </p>
            <p className="pl-5">
              {snapshot.models_source ? t('config_catalog_from', { path: snapshot.models_source }) : t('config_catalog_missing')}
              {snapshot.codex_defaults.found && snapshot.codex_defaults.model && (
                <span>
                  {' · '}
                  {t('config_source_codex')}: <span className="font-mono">{snapshot.codex_defaults.model}</span>
                  {snapshot.codex_defaults.effort ? ` / ${snapshot.codex_defaults.effort}` : ''}
                </span>
              )}
            </p>
          </div>
        </div>
      </div>
      {!readOnly && (
        <div
          className={cx(
            'flex shrink-0 items-center gap-2 border-t px-3 py-2 transition-colors',
            dirty ? 'border-accent/40 bg-accent-soft/40' : 'border-line-subtle',
          )}
        >
          <span className="text-[12px] text-ink-muted">{dirty ? t('config_changes', { n: changes.length }) : ''}</span>
          <div className="flex-1" />
          <Button variant="ghost" disabled={!dirty || saving} onClick={onDiscard}>
            <RotateCcw className="size-3.5" />
            {t('config_discard')}
          </Button>
          <Button variant="primary" disabled={!dirty || saving || invalidModel || invalidRetention} onClick={onSave}>
            {saving ? <Spinner className="size-3.5 text-surface" /> : <Save className="size-3.5" />}
            {saving ? t('config_saving') : t('config_save')}
          </Button>
        </div>
      )}
    </div>
  );
}
