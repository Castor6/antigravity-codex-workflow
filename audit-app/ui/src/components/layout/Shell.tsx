import { BarChart3, Languages, MessagesSquare, Moon, PanelLeftClose, PanelLeftOpen, Search, SlidersHorizontal, Sun, X } from 'lucide-react';
import type { ReactNode } from 'react';
import { HOST_ORDER, type Filters, type GroupingResult } from '../../lib/grouping';
import { useI18n } from '../../lib/i18n';
import { CodexWorkerLogo } from '../common/icons';
import { cx, IconButton } from '../common/primitives';
import { ConnectionIndicator, HostMark, HostSwitcher, ProjectList, ProjectSelect, useHostTitle, useUpdatedTitle } from './controls';

export type View = 'sessions' | 'stats' | 'config';

export interface ShellProps {
  view: View;
  onView: (v: View) => void;
  filters: Filters;
  onFilters: (patch: Partial<Filters>) => void;
  grouping: GroupingResult;
  onOpenSearch: () => void;
  live: { lastUpdated: number | null; failures: number };
  theme: 'light' | 'dark';
  /** Hidden when the host (Antigravity) owns the theme. */
  onToggleTheme: (() => void) | null;
  configAvailable: boolean;
}

function NavItem({ active, icon, label, onClick }: { active: boolean; icon: ReactNode; label: string; onClick: () => void }) {
  return (
    <button
      type="button"
      onClick={onClick}
      className={cx(
        'flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-[12.5px] font-medium transition-colors',
        active ? 'bg-surface-subtle text-ink' : 'text-ink-muted hover:bg-surface-subtle/60 hover:text-ink',
      )}
    >
      {icon}
      {label}
    </button>
  );
}

/** Project mark + name; the tooltip says when the data was last refreshed. */
function AppTitle({ lastUpdated }: { lastUpdated: number | null }) {
  const { t } = useI18n();
  const updated = useUpdatedTitle(lastUpdated);
  return (
    <span title={updated} className="flex min-w-0 items-center gap-1.5 text-[13px] font-semibold text-ink">
      <CodexWorkerLogo className="size-4 shrink-0" />
      <span className="truncate">{t('app_title')}</span>
    </span>
  );
}

function ThemeLangButtons({ theme, onToggleTheme }: Pick<ShellProps, 'theme' | 'onToggleTheme'>) {
  const { t, lang, setLang } = useI18n();
  return (
    <>
      {onToggleTheme && (
        <IconButton label={theme === 'dark' ? t('theme_light') : t('theme_dark')} onClick={onToggleTheme}>
          {theme === 'dark' ? <Sun className="size-3.5" /> : <Moon className="size-3.5" />}
        </IconButton>
      )}
      <IconButton label={t('lang_toggle')} onClick={() => setLang(lang === 'zh' ? 'en' : 'zh')}>
        <Languages className="size-3.5" />
      </IconButton>
    </>
  );
}

export function Sidebar(props: ShellProps & { onCollapse: () => void }) {
  const { t } = useI18n();
  const { view, onView, filters, onFilters, grouping, onOpenSearch, live, theme, onToggleTheme, configAvailable, onCollapse } = props;
  return (
    <aside className="flex min-w-0 flex-1 flex-col border-r border-line-subtle bg-surface-muted">
      <div className="flex items-center gap-1.5 pt-2.5 pr-1.5 pb-2 pl-3">
        <AppTitle lastUpdated={live.lastUpdated} />
        <ConnectionIndicator {...live} />
        <div className="flex-1" />
        <IconButton label={t('sidebar_collapse')} onClick={onCollapse} className="size-6">
          <PanelLeftClose className="size-3.5" />
        </IconButton>
      </div>
      <div className="px-3 pb-2">
        <HostSwitcher
          value={filters.host}
          counts={grouping.hostCounts}
          running={grouping.hostRunning}
          onChange={(host) => onFilters({ host })}
          compact
        />
      </div>
      <div className="px-3 pb-2">
        <button
          type="button"
          onClick={onOpenSearch}
          className="flex h-7 w-full items-center gap-2 rounded-md border border-line bg-surface px-2 text-xs text-ink-subtle hover:border-ink-subtle"
        >
          <Search className="size-3.5" />
          <span className="flex-1 truncate text-left">{filters.query || t('kbd_search')}</span>
          <kbd className="font-sans text-[10px]">⌘K</kbd>
        </button>
      </div>
      <div className="flex h-6 items-center justify-between pr-2 pl-3 text-[11px] font-medium tracking-wide text-ink-subtle uppercase">
        <span>{t('projects')}</span>
        {filters.project !== null && (
          <button
            type="button"
            onClick={() => onFilters({ project: null })}
            className="inline-flex items-center gap-0.5 rounded px-1 py-px font-normal tracking-normal normal-case hover:bg-surface-subtle hover:text-ink"
          >
            <X className="size-3" />
            {t('clear_project')}
          </button>
        )}
      </div>
      <div className="min-h-0 flex-1 overflow-y-auto px-2 pb-2">
        <ProjectList projects={grouping.projects} value={filters.project} onChange={(project) => onFilters({ project })} />
      </div>
      <nav className="flex flex-col gap-px border-t border-line-subtle px-2 py-2">
        <NavItem active={view === 'sessions'} onClick={() => onView('sessions')} icon={<MessagesSquare className="size-3.5" />} label={t('nav_sessions')} />
        <NavItem active={view === 'stats'} onClick={() => onView('stats')} icon={<BarChart3 className="size-3.5" />} label={t('nav_stats')} />
        {configAvailable && (
          <NavItem active={view === 'config'} onClick={() => onView('config')} icon={<SlidersHorizontal className="size-3.5" />} label={t('nav_config')} />
        )}
      </nav>
      <div className="flex items-center gap-1 border-t border-line-subtle px-2 py-1.5">
        <ThemeLangButtons theme={theme} onToggleTheme={onToggleTheme} />
      </div>
    </aside>
  );
}

/** Collapsed sidebar: an icon rail with hosts and navigation; projects need the full sidebar. */
export function SidebarRail(props: ShellProps & { onExpand: () => void }) {
  const { t } = useI18n();
  const { view, onView, filters, onFilters, grouping, onOpenSearch, live, theme, onToggleTheme, configAvailable, onExpand } = props;
  const updated = useUpdatedTitle(live.lastUpdated);
  const hostTitle = useHostTitle();
  const divider = <div className="my-1 h-px w-6 bg-line-subtle" />;
  return (
    <aside className="flex min-w-0 flex-1 flex-col items-center gap-0.5 border-r border-line-subtle bg-surface-muted py-2.5">
      <span title={`${t('app_title')} · ${updated}`} className="mb-1 text-ink">
        <CodexWorkerLogo className="size-5" />
      </span>
      <IconButton label={t('sidebar_expand')} onClick={onExpand}>
        <PanelLeftOpen className="size-3.5" />
      </IconButton>
      <IconButton label={t('kbd_search')} onClick={onOpenSearch} active={Boolean(filters.query)}>
        <Search className="size-3.5" />
      </IconButton>
      {divider}
      {HOST_ORDER.map((h) => (
        <IconButton
          key={h}
          label={`${hostTitle(h, grouping.hostRunning[h])} (${grouping.hostCounts[h]})`}
          active={filters.host === h}
          aria-pressed={filters.host === h}
          onClick={() => onFilters({ host: h })}
        >
          <HostMark host={h} running={grouping.hostRunning[h]} />
        </IconButton>
      ))}
      {divider}
      <IconButton label={t('nav_sessions')} active={view === 'sessions'} onClick={() => onView('sessions')}>
        <MessagesSquare className="size-3.5" />
      </IconButton>
      <IconButton label={t('nav_stats')} active={view === 'stats'} onClick={() => onView('stats')}>
        <BarChart3 className="size-3.5" />
      </IconButton>
      {configAvailable && (
        <IconButton label={t('nav_config')} active={view === 'config'} onClick={() => onView('config')}>
          <SlidersHorizontal className="size-3.5" />
        </IconButton>
      )}
      <div className="flex-1" />
      <span className="mb-1.5 empty:hidden">
        <ConnectionIndicator {...live} />
      </span>
      <ThemeLangButtons theme={theme} onToggleTheme={onToggleTheme} />
    </aside>
  );
}

/** Compact header for the Antigravity side panel (~360–520px) and other narrow widths. */
export function TopBar(props: ShellProps) {
  const { t } = useI18n();
  const { view, onView, filters, onFilters, grouping, onOpenSearch, live, theme, onToggleTheme, configAvailable } = props;
  return (
    <header className="flex shrink-0 flex-col gap-2 border-b border-line-subtle bg-surface px-3 pt-2.5 pb-2">
      <div className="flex items-center gap-1">
        <span className="mr-1 flex min-w-0 items-center gap-1.5">
          <AppTitle lastUpdated={live.lastUpdated} />
          <ConnectionIndicator {...live} />
        </span>
        <div className="flex-1" />
        <IconButton label={t('kbd_search')} onClick={onOpenSearch} active={Boolean(filters.query)}>
          <Search className="size-3.5" />
        </IconButton>
        <IconButton label={t('nav_sessions')} active={view === 'sessions'} onClick={() => onView('sessions')}>
          <MessagesSquare className="size-3.5" />
        </IconButton>
        <IconButton label={t('nav_stats')} active={view === 'stats'} onClick={() => onView('stats')}>
          <BarChart3 className="size-3.5" />
        </IconButton>
        {configAvailable && (
          <IconButton label={t('nav_config')} active={view === 'config'} onClick={() => onView('config')}>
            <SlidersHorizontal className="size-3.5" />
          </IconButton>
        )}
        <ThemeLangButtons theme={theme} onToggleTheme={onToggleTheme} />
      </div>
      {view !== 'config' && (
        <div className="flex items-center gap-2">
          <HostSwitcher
            value={filters.host}
            counts={grouping.hostCounts}
            running={grouping.hostRunning}
            onChange={(host) => onFilters({ host })}
            compact
          />
          <ProjectSelect
            className="w-0 min-w-[96px] flex-1"
            projects={grouping.projects}
            value={filters.project}
            onChange={(project) => onFilters({ project })}
          />
        </div>
      )}
    </header>
  );
}
