import { BarChart3, Languages, MessagesSquare, Moon, Search, SlidersHorizontal, Sun, X } from 'lucide-react';
import type { ReactNode } from 'react';
import type { Filters, GroupingResult } from '../../lib/grouping';
import { useI18n } from '../../lib/i18n';
import { cx, IconButton } from '../common/primitives';
import { HostSwitcher, LiveIndicator, ProjectList, ProjectSelect } from './controls';

export type View = 'sessions' | 'stats' | 'config';

export interface ShellProps {
  view: View;
  onView: (v: View) => void;
  filters: Filters;
  onFilters: (patch: Partial<Filters>) => void;
  grouping: GroupingResult;
  onOpenSearch: () => void;
  live: { lastUpdated: number | null; failures: number; running: number };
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

export function Sidebar(props: ShellProps) {
  const { t, lang, setLang } = useI18n();
  const { view, onView, filters, onFilters, grouping, onOpenSearch, live, theme, onToggleTheme, configAvailable } = props;
  return (
    <aside className="flex w-60 shrink-0 flex-col border-r border-line-subtle bg-surface-muted">
      <div className="flex items-center justify-between px-3 pt-3 pb-2">
        <span className="text-[13px] font-semibold text-ink">{t('app_title')}</span>
        <LiveIndicator {...live} />
      </div>
      <div className="px-3 pb-2">
        <HostSwitcher value={filters.host} counts={grouping.hostCounts} onChange={(host) => onFilters({ host })} compact />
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
        {onToggleTheme && (
          <IconButton label={theme === 'dark' ? t('theme_light') : t('theme_dark')} onClick={onToggleTheme}>
            {theme === 'dark' ? <Sun className="size-3.5" /> : <Moon className="size-3.5" />}
          </IconButton>
        )}
        <IconButton label={t('lang_toggle')} onClick={() => setLang(lang === 'zh' ? 'en' : 'zh')}>
          <Languages className="size-3.5" />
        </IconButton>
      </div>
    </aside>
  );
}

/** Compact header for the Antigravity side panel (~360–520px) and other narrow widths. */
export function TopBar(props: ShellProps) {
  const { t, lang, setLang } = useI18n();
  const { view, onView, filters, onFilters, grouping, onOpenSearch, live, theme, onToggleTheme, configAvailable } = props;
  return (
    <header className="flex shrink-0 flex-col gap-2 border-b border-line-subtle bg-surface px-3 pt-2.5 pb-2">
      <div className="flex items-center gap-1">
        <span className="mr-1 text-[13px] font-semibold text-ink">{t('app_title')}</span>
        <LiveIndicator {...live} />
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
        {onToggleTheme && (
          <IconButton label={theme === 'dark' ? t('theme_light') : t('theme_dark')} onClick={onToggleTheme}>
            {theme === 'dark' ? <Sun className="size-3.5" /> : <Moon className="size-3.5" />}
          </IconButton>
        )}
        <IconButton label={t('lang_toggle')} onClick={() => setLang(lang === 'zh' ? 'en' : 'zh')}>
          <Languages className="size-3.5" />
        </IconButton>
      </div>
      {view !== 'config' && (
        <div className="flex items-center gap-2">
          <HostSwitcher value={filters.host} counts={grouping.hostCounts} onChange={(host) => onFilters({ host })} compact />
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
