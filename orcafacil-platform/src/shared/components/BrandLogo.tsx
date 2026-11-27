import { cn } from '@shared/lib/cn'

interface BrandLogoProps {
  size?: 'sm' | 'md' | 'lg'
  showName?: boolean
  showSubtitle?: boolean
  dark?: boolean
  className?: string
}

const markSizes = {
  sm: 'h-9 w-9 rounded-lg',
  md: 'h-11 w-11 rounded-xl',
  lg: 'h-12 w-12 rounded-xl',
}

const titleSizes = {
  sm: 'text-base',
  md: 'text-lg',
  lg: 'text-xl',
}

export function BrandLogo({
  size = 'md',
  showName = true,
  showSubtitle = false,
  dark = false,
  className,
}: BrandLogoProps) {
  return (
    <div className={cn('inline-flex min-w-0 max-w-full items-center', className)}>
      <img
        src="/gestiva-mark.png"
        alt="Gestiva Soft — Gestão Comercial"
        className={cn(
          'shrink-0 object-cover shadow-xs ring-1 ring-white/10',
          markSizes[size],
        )}
      />
      <div
        aria-hidden={!showName}
        className={cn(
          'min-w-0 overflow-hidden text-left transition-all duration-300 ease-out',
          showName ? 'ml-2.5 max-w-[240px] opacity-100' : 'ml-0 max-w-0 opacity-0',
        )}
      >
        <div
          className={cn(
            'truncate font-extrabold tracking-tight leading-none',
            titleSizes[size],
            dark ? 'text-white' : 'text-[#0E222B] dark:text-white',
          )}
        >
          Gesti<span className="text-[#34D366]">va</span>{' '}
          <span className="font-normal text-[#34D366]">Soft</span>
        </div>
        <div
          className={cn(
            'mt-1 truncate text-[9px] font-semibold uppercase tracking-[0.22em]',
            dark ? 'text-[#86EFAC]' : 'text-[#334155] dark:text-slate-300',
          )}
        >
          Gestão Comercial
        </div>
        {showSubtitle && (
          <div
            className={cn(
              'mt-0.5 truncate text-[9px] font-medium tracking-wide',
              dark ? 'text-slate-300' : 'text-slate-500 dark:text-slate-400',
            )}
          >
            Mais controle. Mais resultados.
          </div>
        )}
      </div>
    </div>
  )
}
