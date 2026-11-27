import { cn } from '@shared/lib/cn'

interface GestivaDashboardMockupProps {
  className?: string
}

const KPIS = [
  { label: 'Faturamento', value: 'R$ 128.450', delta: '+12,4%', tone: 'text-[#2E9E3B]' },
  { label: 'Saldo em Caixa', value: 'R$ 42.870', delta: '+5,1%', tone: 'text-[#1E7E34]' },
  { label: 'Vendas no mês', value: '386', delta: '+8,7%', tone: 'text-[#2E9E3B]' },
]

const STOCK_ROWS = [
  { name: 'Produto Premium A', qty: '248 un', pct: 82, color: 'bg-[#2E9E3B]' },
  { name: 'Linha Essencial B', qty: '116 un', pct: 56, color: 'bg-[#45B636]' },
  { name: 'Kit Profissional C', qty: '24 un', pct: 18, color: 'bg-amber-400' },
]

const BARS = [38, 52, 44, 66, 58, 78, 70, 92]

/**
 * Mockup ilustrativo do Dashboard ERP Gestiva (apenas decorativo, sem dados reais).
 * Segue a paleta da marca: #2E9E3B, #45B636 e #162C36.
 */
export function GestivaDashboardMockup({ className }: GestivaDashboardMockupProps) {
  return (
    <div
      role="img"
      aria-label="Dashboard gerencial Gestiva — Gestão Comercial com faturamento, saldo em caixa, vendas, fluxo financeiro e controle de estoque em tempo real"
      className={cn('relative mx-auto w-full max-w-xl', className)}
    >
      <div
        aria-hidden="true"
        className="absolute -inset-6 rounded-[2.5rem] bg-gradient-to-tr from-[#2E9E3B]/25 via-[#45B636]/15 to-transparent blur-3xl"
      />

      <div className="relative overflow-hidden rounded-3xl border border-white/70 bg-white/85 shadow-2xl shadow-[#162C36]/20 ring-1 ring-[#E2E8F0] backdrop-blur-xl">
        {/* Barra superior */}
        <div className="flex items-center justify-between bg-gradient-to-r from-[#162C36] to-[#1E3A47] px-4 py-2.5">
          <div className="flex items-center gap-1.5">
            <span className="h-2.5 w-2.5 rounded-full bg-white/30" />
            <span className="h-2.5 w-2.5 rounded-full bg-white/30" />
            <span className="h-2.5 w-2.5 rounded-full bg-white/30" />
          </div>
          <span className="text-[11px] font-semibold tracking-wide text-white/90">
            Gestiva • Dashboard Gerencial
          </span>
          <span className="inline-flex items-center gap-1 rounded-full bg-[#45B636]/20 px-2 py-0.5 text-[10px] font-semibold text-[#86EFAC]">
            <span className="h-1.5 w-1.5 rounded-full bg-[#45B636]" />
            Tempo real
          </span>
        </div>

        <div className="space-y-3 p-4 sm:p-5">
          {/* Indicadores */}
          <div className="grid grid-cols-3 gap-2 sm:gap-3">
            {KPIS.map((kpi) => (
              <div
                key={kpi.label}
                className="rounded-2xl border border-[#E2E8F0] bg-white p-2.5 sm:p-3 shadow-sm"
              >
                <p className="truncate text-[9px] sm:text-[10px] font-semibold uppercase tracking-wide text-[#334155]/70">
                  {kpi.label}
                </p>
                <p className="mt-1 truncate text-sm sm:text-base font-extrabold text-[#162C36]">
                  {kpi.value}
                </p>
                <p className={cn('text-[10px] font-bold', kpi.tone)}>{kpi.delta}</p>
              </div>
            ))}
          </div>

          {/* Gráfico financeiro */}
          <div className="rounded-2xl border border-[#E2E8F0] bg-white p-3 sm:p-4 shadow-sm">
            <div className="mb-2 flex items-center justify-between">
              <p className="text-xs font-bold text-[#162C36]">Fluxo financeiro</p>
              <span className="rounded-full bg-[#2E9E3B]/10 px-2 py-0.5 text-[10px] font-semibold text-[#2E9E3B]">
                Últimos 30 dias
              </span>
            </div>
            <svg viewBox="0 0 320 110" className="h-24 w-full" aria-hidden="true">
              <defs>
                <linearGradient id="gv-area" x1="0" y1="0" x2="0" y2="1">
                  <stop offset="0%" stopColor="#2E9E3B" stopOpacity="0.32" />
                  <stop offset="100%" stopColor="#2E9E3B" stopOpacity="0" />
                </linearGradient>
                <linearGradient id="gv-line" x1="0" y1="0" x2="1" y2="0">
                  <stop offset="0%" stopColor="#162C36" />
                  <stop offset="50%" stopColor="#2E9E3B" />
                  <stop offset="100%" stopColor="#45B636" />
                </linearGradient>
              </defs>
              {[25, 55, 85].map((y) => (
                <line key={y} x1="0" x2="320" y1={y} y2={y} stroke="#E2E8F0" strokeDasharray="3 4" />
              ))}
              <path
                d="M0 88 C30 80 50 58 80 62 S130 38 160 44 S220 22 250 28 S300 12 320 8 L320 110 L0 110 Z"
                fill="url(#gv-area)"
              />
              <path
                d="M0 88 C30 80 50 58 80 62 S130 38 160 44 S220 22 250 28 S300 12 320 8"
                fill="none"
                stroke="url(#gv-line)"
                strokeWidth="3"
                strokeLinecap="round"
              />
              <circle cx="250" cy="28" r="5" fill="#fff" stroke="#2E9E3B" strokeWidth="3" />
            </svg>
          </div>

          {/* Vendas + Estoque */}
          <div className="grid grid-cols-5 gap-2 sm:gap-3">
            <div className="col-span-2 rounded-2xl border border-[#E2E8F0] bg-white p-3 shadow-sm">
              <p className="text-[11px] font-bold text-[#162C36]">Vendas</p>
              <div className="mt-2 flex h-16 items-end gap-1">
                {BARS.map((h, i) => (
                  <span
                    key={i}
                    style={{ height: `${h}%` }}
                    className={cn(
                      'flex-1 rounded-t-md',
                      i === BARS.length - 1
                        ? 'bg-gradient-to-t from-[#1E7E34] to-[#45B636]'
                        : 'bg-[#2E9E3B]/25',
                    )}
                  />
                ))}
              </div>
            </div>
            <div className="col-span-3 rounded-2xl border border-[#E2E8F0] bg-white p-3 shadow-sm">
              <p className="text-[11px] font-bold text-[#162C36]">Controle de estoque</p>
              <div className="mt-2 space-y-2">
                {STOCK_ROWS.map((row) => (
                  <div key={row.name}>
                    <div className="flex items-center justify-between text-[10px] font-semibold text-[#334155]">
                      <span className="truncate pr-2">{row.name}</span>
                      <span>{row.qty}</span>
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
      <div className="absolute -bottom-4 -left-2 hidden sm:flex items-center gap-2.5 rounded-2xl border border-white/70 bg-white/95 px-3.5 py-2.5 shadow-xl shadow-[#162C36]/15 backdrop-blur-md">
        <span className="flex h-8 w-8 items-center justify-center rounded-xl bg-gradient-to-br from-[#2E9E3B] to-[#45B636] text-xs font-black text-white">
          87%
        </span>
        <div>
          <p className="text-[11px] font-bold text-[#162C36]">Meta do mês</p>
          <p className="text-[10px] text-[#334155]/70">Mais controle. Mais resultados.</p>
        </div>
      </div>
    </div>
  )
}
