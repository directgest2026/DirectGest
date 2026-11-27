import { cn } from '@shared/lib/cn'

interface DirectGestDashboardMockupProps {
  className?: string
}

const KPIS = [
  { label: 'Faturamento', value: 'R$ 128.450', delta: '+12,4%', tone: 'text-[#15803D]' },
  { label: 'Saldo em Caixa', value: 'R$ 42.870', delta: '+5,1%', tone: 'text-[#0284C7]' },
  { label: 'Vendas no mês', value: '386', delta: '+8,7%', tone: 'text-[#F5820D]' },
]

const STOCK_ROWS = [
  { name: 'Produto Premium A', qty: '248 un', pct: 82, color: 'bg-[#0F294A]' },
  { name: 'Linha Essencial B', qty: '116 un', pct: 56, color: 'bg-[#F5820D]' },
  { name: 'Kit Profissional C', qty: '24 un', pct: 18, color: 'bg-[#D97706]' },
]

const BARS = [38, 52, 44, 66, 58, 78, 70, 92]

/**
 * Mockup ilustrativo do Dashboard ERP Direct Gest (apenas decorativo, sem dados reais).
 * Segue a paleta da marca: Azul-Marinho (#0F294A) e Laranja-Âmbar (#F5820D).
 */
export function DirectGestDashboardMockup({ className }: DirectGestDashboardMockupProps) {
  return (
    <div
      role="img"
      aria-label="Dashboard gerencial Direct Gest — Sistema de Gestão com faturamento, saldo em caixa, vendas, fluxo financeiro e controle de estoque em tempo real"
      className={cn('relative mx-auto w-full max-w-xl', className)}
    >
      <div
        aria-hidden="true"
        className="absolute -inset-6 rounded-[2.5rem] bg-gradient-to-tr from-[#0F294A]/20 via-[#F5820D]/15 to-transparent blur-3xl"
      />

      <div className="relative overflow-hidden rounded-2xl border border-[#E2E8F0] bg-white/95 shadow-2xl shadow-[#0F294A]/15 ring-1 ring-white/60 backdrop-blur-xl">
        {/* Barra superior */}
        <div className="flex items-center justify-between bg-[#0F294A] px-4 py-2.5">
          <div className="flex items-center gap-1.5">
            <span className="h-2.5 w-2.5 rounded-full bg-white/30" />
            <span className="h-2.5 w-2.5 rounded-full bg-white/30" />
            <span className="h-2.5 w-2.5 rounded-full bg-white/30" />
          </div>
          <span className="text-[11px] font-semibold tracking-wide text-white/95">
            Direct Gest • Painel Gerencial
          </span>
          <span className="inline-flex items-center gap-1 rounded-full bg-[#F5820D]/20 px-2 py-0.5 text-[10px] font-semibold text-[#FBB03B]">
            <span className="h-1.5 w-1.5 rounded-full bg-[#F5820D]" />
            Tempo real
          </span>
        </div>

        <div className="space-y-3 p-4 sm:p-5 bg-[#F8FAFC]/60">
          {/* Indicadores */}
          <div className="grid grid-cols-3 gap-2 sm:gap-3">
            {KPIS.map((kpi) => (
              <div
                key={kpi.label}
                className="rounded-xl border border-[#E2E8F0] bg-white p-2.5 sm:p-3 shadow-xs"
              >
                <p className="truncate text-[9px] sm:text-[10px] font-semibold uppercase tracking-wide text-[#475569]">
                  {kpi.label}
                </p>
                <p className="mt-1 truncate text-sm sm:text-base font-extrabold text-[#0F172A]">
                  {kpi.value}
                </p>
                <p className={cn('text-[10px] font-bold', kpi.tone)}>{kpi.delta}</p>
              </div>
            ))}
          </div>

          {/* Gráfico financeiro */}
          <div className="rounded-xl border border-[#E2E8F0] bg-white p-3 sm:p-4 shadow-xs">
            <div className="mb-2 flex items-center justify-between">
              <p className="text-xs font-bold text-[#0F294A]">Fluxo financeiro</p>
              <span className="rounded-full bg-[#FFF7ED] border border-[#FED7AA] px-2 py-0.5 text-[10px] font-semibold text-[#D96B00]">
                Últimos 30 dias
              </span>
            </div>
            <svg viewBox="0 0 320 110" className="h-24 w-full" aria-hidden="true">
              <defs>
                <linearGradient id="dg-area" x1="0" y1="0" x2="0" y2="1">
                  <stop offset="0%" stopColor="#F5820D" stopOpacity="0.28" />
                  <stop offset="100%" stopColor="#F5820D" stopOpacity="0" />
                </linearGradient>
                <linearGradient id="dg-line" x1="0" y1="0" x2="1" y2="0">
                  <stop offset="0%" stopColor="#0F294A" />
                  <stop offset="55%" stopColor="#1E4D8C" />
                  <stop offset="100%" stopColor="#F5820D" />
                </linearGradient>
              </defs>
              {[25, 55, 85].map((y) => (
                <line key={y} x1="0" x2="320" y1={y} y2={y} stroke="#E2E8F0" strokeDasharray="3 4" />
              ))}
              <path
                d="M0 88 C30 80 50 58 80 62 S130 38 160 44 S220 22 250 28 S300 12 320 8 L320 110 L0 110 Z"
                fill="url(#dg-area)"
              />
              <path
                d="M0 88 C30 80 50 58 80 62 S130 38 160 44 S220 22 250 28 S300 12 320 8"
                fill="none"
                stroke="url(#dg-line)"
                strokeWidth="3"
                strokeLinecap="round"
              />
              <circle cx="250" cy="28" r="5" fill="#fff" stroke="#F5820D" strokeWidth="3" />
            </svg>
          </div>

          {/* Vendas + Estoque */}
          <div className="grid grid-cols-5 gap-2 sm:gap-3">
            <div className="col-span-2 rounded-xl border border-[#E2E8F0] bg-white p-3 shadow-xs">
              <p className="text-[11px] font-bold text-[#0F294A]">Vendas</p>
              <div className="mt-2 flex h-16 items-end gap-1">
                {BARS.map((h, i) => (
                  <span
                    key={i}
                    style={{ height: `${h}%` }}
                    className={cn(
                      'flex-1 rounded-t-md',
                      i === BARS.length - 1
                        ? 'bg-gradient-to-t from-[#D96B00] to-[#F5820D]'
                        : 'bg-[#0F294A]/20',
                    )}
                  />
                ))}
              </div>
            </div>
            <div className="col-span-3 rounded-xl border border-[#E2E8F0] bg-white p-3 shadow-xs">
              <p className="text-[11px] font-bold text-[#0F294A]">Controle de estoque</p>
              <div className="mt-2 space-y-2">
                {STOCK_ROWS.map((row) => (
                  <div key={row.name}>
                    <div className="flex items-center justify-between text-[10px] font-semibold text-[#475569]">
                      <span className="truncate pr-2">{row.name}</span>
                      <span className="text-[#0F172A]">{row.qty}</span>
                    </div>
                    <div className="mt-1 h-1.5 overflow-hidden rounded-full bg-[#E2E8F0]">
                      <div className={cn('h-full rounded-full', row.color)} style={{ width: `${row.pct}%` }} />
                    </div>
                  </div>
                ))}
              </div>
            </div>
          </div>
        </div>
      </div>

      {/* Cartão flutuante */}
      <div className="absolute -bottom-4 -left-2 hidden sm:flex items-center gap-2.5 rounded-xl border border-[#E2E8F0] bg-white/95 px-3.5 py-2.5 shadow-xl shadow-[#0F294A]/15 backdrop-blur-md">
        <span className="flex h-8 w-8 items-center justify-center rounded-lg bg-[#F5820D] text-xs font-black text-white">
          87%
        </span>
        <div>
          <p className="text-[11px] font-bold text-[#0F294A]">Meta do mês</p>
          <p className="text-[10px] text-[#475569]">Direct Gest • Sistema de Gestão</p>
        </div>
      </div>
    </div>
  )
}
