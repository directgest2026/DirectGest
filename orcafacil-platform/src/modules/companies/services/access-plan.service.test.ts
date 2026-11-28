import { describe, it, expect, vi, beforeEach } from 'vitest'
import {
  SYSTEM_DEFAULT_ACCESS_PLANS,
  MIN_SYSTEM_ACCESS_PLANS,
  accessPlanService,
  getPlanSlug,
  resolvePlanFromSlugOrId,
} from './access-plan.service'
import { planTermsService } from '@shared/services/plan-terms.service'

const mockRpc = vi.fn()

vi.mock('@app/config/supabase', () => ({
  supabase: {
    rpc: (...args: unknown[]) => mockRpc(...args),
    from: vi.fn(() => ({
      select: vi.fn().mockReturnThis(),
      eq: vi.fn().mockReturnThis(),
      single: vi.fn().mockResolvedValue({
        data: null,
        error: { message: 'Table offline in mock' },
      }),
    })),
  },
}))

describe('accessPlanService - Slugs e URLs Amigáveis', () => {
  it('retorna os slugs encurtados corretos para cada plano', () => {
    expect(getPlanSlug('00000000-0000-4000-8000-000000000001')).toBe('basico')
    expect(getPlanSlug('00000000-0000-4000-8000-000000000002')).toBe('basico-pdv')
    expect(getPlanSlug('00000000-0000-4000-8000-000000000003')).toBe('completo')
    expect(getPlanSlug('00000000-0000-4000-8000-000000000004')).toBe('completo-fiscal')
    expect(getPlanSlug('00000000-0000-4000-8000-000000000005')).toBe('pdv-fiscal')
  })

  it('resolve o plano a partir de slug amigável curto', () => {
    const plan = resolvePlanFromSlugOrId('basico-pdv', SYSTEM_DEFAULT_ACCESS_PLANS)
    expect(plan).toBeDefined()
    expect(plan?.id).toBe('00000000-0000-4000-8000-000000000002')
    expect(plan?.name).toBe('Básico + PDV sem NF-e')
  })

  it('resolve o plano a partir de número simplificado', () => {
    const plan2 = resolvePlanFromSlugOrId('2', SYSTEM_DEFAULT_ACCESS_PLANS)
    expect(plan2).toBeDefined()
    expect(plan2?.id).toBe('00000000-0000-4000-8000-000000000002')

    const plan1 = resolvePlanFromSlugOrId('1', SYSTEM_DEFAULT_ACCESS_PLANS)
    expect(plan1?.id).toBe('00000000-0000-4000-8000-000000000001')

    const plan3 = resolvePlanFromSlugOrId('3', SYSTEM_DEFAULT_ACCESS_PLANS)
    expect(plan3?.id).toBe('00000000-0000-4000-8000-000000000003')
  })

  it('mantém compatibilidade total com o UUID legado longo', () => {
    const plan = resolvePlanFromSlugOrId(
      '00000000-0000-4000-8000-000000000002',
      SYSTEM_DEFAULT_ACCESS_PLANS,
    )
    expect(plan).toBeDefined()
    expect(plan?.id).toBe('00000000-0000-4000-8000-000000000002')
  })

  it('permite que planTermsService busque termos usando o slug curto', async () => {
    const term = await planTermsService.getTermForPlan('basico-pdv')
    expect(term).toBeDefined()
    expect(term.planId).toBe('00000000-0000-4000-8000-000000000002')
    expect(term.title).toContain('Básico + PDV sem NF-e')
  })

  describe('Remoção de planos e sincronização exata de quantidade com /#planos', () => {
    beforeEach(() => {
      localStorage.clear()
      mockRpc.mockReset()
    })

    it('permite manter 2, 3, 4, 5 ou mais planos e reflete exatamente a mesma quantidade em list() e listPublic() (/#planos)', async () => {
      expect(MIN_SYSTEM_ACCESS_PLANS).toBe(1)

      let dbPlans = SYSTEM_DEFAULT_ACCESS_PLANS.map((p) => ({
        id: p.id,
        name: p.name,
        description: p.description,
        module_codes: p.modules,
        is_active: p.isActive,
        is_system: p.isSystem,
        is_locked: p.isLocked,
        monthly_price: p.monthlyPrice,
      }))

      mockRpc.mockImplementation((fnName: string, params?: Record<string, unknown>) => {
        if (fnName === 'admin_list_access_plans' || fnName === 'public_list_access_plans') {
          return Promise.resolve({
            data: [...dbPlans],
            error: null,
          })
        }
        if (fnName === 'admin_delete_access_plan') {
          dbPlans = dbPlans.filter((p) => p.id !== params?.p_id)
          return Promise.resolve({ data: null, error: null })
        }
        if (fnName === 'admin_save_access_plan') {
          const newPlan = {
            id: (params?.p_id as string) || `00000000-0000-4000-8000-00000000000${dbPlans.length + 1}`,
            name: params?.p_name as string,
            description: params?.p_description as string,
            module_codes: params?.p_module_codes as string[],
            is_active: params?.p_is_active as boolean,
            is_system: false,
            is_locked: false,
            monthly_price: (params?.p_monthly_price as number) ?? 149.9,
          }
          const idx = dbPlans.findIndex((p) => p.id === newPlan.id)
          if (idx >= 0) dbPlans[idx] = newPlan
          else dbPlans.push(newPlan)
          return Promise.resolve({ data: newPlan, error: null })
        }
        return Promise.resolve({ data: null, error: null })
      })

      // Inicialmente temos 4 planos cadastrados
      const initialAdmin = await accessPlanService.list()
      const initialPublic = await accessPlanService.listPublic()
      expect(initialAdmin.success && initialAdmin.data.length).toBe(4)
      expect(initialPublic).toHaveLength(4)

      // Caso tenha 2 planos cadastrados em "Gerenciar planos de acesso", deve aparecer somente 2 em /#planos
      await accessPlanService.remove('00000000-0000-4000-8000-000000000003')
      await accessPlanService.remove('00000000-0000-4000-8000-000000000004')

      const admin2 = await accessPlanService.list()
      const public2 = await accessPlanService.listPublic()
      expect(admin2.success && admin2.data).toHaveLength(2)
      expect(public2).toHaveLength(2)
      expect(public2.map((p) => p.id)).toEqual([
        '00000000-0000-4000-8000-000000000001',
        '00000000-0000-4000-8000-000000000002',
      ])

      // Caso tenha 5 planos cadastrados em "Gerenciar planos de acesso", deve aparecer 5 em /#planos
      await accessPlanService.save({
        name: 'Plano 3',
        description: 'Terceiro plano',
        modules: ['MOD-01'],
        isActive: true,
        monthlyPrice: 159.9,
      })
      await accessPlanService.save({
        name: 'Plano 4',
        description: 'Quarto plano',
        modules: ['MOD-01'],
        isActive: true,
        monthlyPrice: 199.9,
      })
      await accessPlanService.save({
        name: 'Plano 5 Enterprise',
        description: 'Quinto plano',
        modules: ['MOD-01'],
        isActive: true,
        monthlyPrice: 249.9,
      })

      const admin5 = await accessPlanService.list()
      const public5 = await accessPlanService.listPublic()
      expect(admin5.success && admin5.data).toHaveLength(5)
      expect(public5).toHaveLength(5)
    })

    it('bloqueia apenas quando resta 1 único plano para não deixar o sistema sem nenhum plano', async () => {
      const onlyOne = SYSTEM_DEFAULT_ACCESS_PLANS.slice(0, 1)
      mockRpc.mockResolvedValue({
        data: onlyOne.map((p) => ({
          id: p.id,
          name: p.name,
          description: p.description,
          module_codes: p.modules,
          is_active: p.isActive,
          is_system: p.isSystem,
          is_locked: p.isLocked,
          monthly_price: p.monthlyPrice,
        })),
        error: null,
      })

      const removeRes = await accessPlanService.remove(onlyOne[0].id)
      expect(removeRes.success).toBe(false)
    })
  })
})
