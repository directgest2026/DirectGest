import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import type { Session, User } from '@supabase/supabase-js'
import { authService, type SignInParams, type SignUpParams } from '../services/auth.service'
import { cashBillsService } from '@modules/cash/services/cash-bills.service'
import { userSessionService } from '@shared/services/user-session.service'
import { purgeAllClientCaches } from '@shared/lib/swr-cache'
import type { ServiceResult, UserProfile } from '@shared/types/common'

export type FontSizePreference = 'small' | 'medium' | 'large'

const FONT_SIZE_STORAGE_PREFIX = 'jb-font-size:'
const FONT_SIZE_PIXELS: Record<FontSizePreference, string> = {
  small: '14px',
  medium: '16px',
  large: '18px',
}

function isFontSizePreference(value: string | null): value is FontSizePreference {
  return value === 'small' || value === 'medium' || value === 'large'
}

interface AuthContextType {
  user: User | null
  mustChangePassword: boolean
  profile: UserProfile | null
  session: Session | null
  isLoading: boolean
  fontSizePreference: FontSizePreference
  setFontSizePreference: (preference: FontSizePreference) => void
  signIn: (params: SignInParams) => Promise<ServiceResult<{ user: User; session: Session }>>
  signUp: (
    params: SignUpParams,
  ) => Promise<ServiceResult<{ user: User | null; session: Session | null }>>
  signOut: () => Promise<ServiceResult<void>>
  refreshProfile: () => Promise<void>
  refreshUser: () => Promise<void>
  revalidateSession: (options?: { force?: boolean }) => Promise<void>
}

const AuthContext = createContext<AuthContextType | undefined>(undefined)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [user, setUser] = useState<User | null>(null)
  const [profile, setProfile] = useState<UserProfile | null>(null)
  const [session, setSession] = useState<Session | null>(null)
  const [isLoading, setIsLoading] = useState(true)
  const [fontSizePreference, setFontSizePreferenceState] = useState<FontSizePreference>('medium')
  const lastUserIdRef = useRef<string | null>(null)
  const lastRevalidateAtRef = useRef<number>(0)

  const loadProfile = useCallback(async (currentUser: User) => {
    const prof = await authService.getProfile(currentUser.id)
    if (prof) {
      prof.email = currentUser.email ?? ''
      setProfile(prof)
    } else {
      setProfile({
        id: currentUser.id,
        displayName: currentUser.user_metadata['display_name'] as string | null,
        avatarUrl: null,
        email: currentUser.email ?? '',
        createdAt: currentUser.created_at,
      })
    }
  }, [])

  const revalidateSession = useCallback(
    async (options?: { force?: boolean }) => {
      const now = Date.now()
      if (!options?.force && now - lastRevalidateAtRef.current < 30_000) {
        return
      }
      lastRevalidateAtRef.current = now

      const { session: validSession, user: validUser, isTransientError } =
        await authService.validateSessionResilient()

      if (validSession && validUser) {
        lastUserIdRef.current = validUser.id
        setSession(validSession)
        setUser((prevUser) => (prevUser?.id === validUser.id ? prevUser : validUser))
        await loadProfile(validUser)
      } else if (!isTransientError) {
        const previousUserId = lastUserIdRef.current
        lastUserIdRef.current = null
        if (previousUserId) {
          purgeAllClientCaches(previousUserId)
        }
        setSession(null)
        setUser(null)
        setProfile(null)
      }
    },
    [loadProfile],
  )

  useEffect(() => {
    let isMounted = true

    // 1. Carrega sessão inicial de forma resiliente (sem deslogar por falha transitória de rede)
    void authService.validateSessionResilient().then(async ({ session: validSession, user: validUser }) => {
      if (!isMounted) return
      if (validSession && validUser) {
        lastUserIdRef.current = validUser.id
        lastRevalidateAtRef.current = Date.now()
        setSession(validSession)
        setUser(validUser)
        await loadProfile(validUser)
      } else {
        lastUserIdRef.current = null
        setSession(null)
        setUser(null)
        setProfile(null)
      }
      if (isMounted) {
        setIsLoading(false)
      }
    })

    // 2. Escuta mudanças na autenticação
    const {
      data: { subscription },
    } = authService.onAuthStateChange(async (event, newSession) => {
      if (!isMounted) return

      // Se o usuário clicou no link de redefinição de senha enviado por e-mail
      if (
        event === 'PASSWORD_RECOVERY' ||
        (typeof window !== 'undefined' && window.location.hash.includes('type=recovery'))
      ) {
        if (window.location.pathname !== '/reset-password') {
          window.location.href = '/reset-password' + window.location.hash
          return
        }
      }

      if (event === 'SIGNED_OUT') {
        const prevUserId = lastUserIdRef.current
        lastUserIdRef.current = null
        purgeAllClientCaches(prevUserId)
        setSession(null)
        setUser(null)
        setProfile(null)
        setIsLoading(false)
        return
      }

      setSession(newSession)
      const nextUser = newSession?.user ?? null

      // Se houve troca de conta sem logout prévio, expurga caches da conta anterior
      if (lastUserIdRef.current && nextUser?.id && lastUserIdRef.current !== nextUser.id) {
        purgeAllClientCaches(lastUserIdRef.current)
      }
      if (nextUser?.id) {
        lastUserIdRef.current = nextUser.id
      }

      setUser((prevUser) => {
        if (
          prevUser?.id &&
          nextUser?.id &&
          prevUser.id === nextUser.id &&
          event !== 'TOKEN_REFRESHED' &&
          event !== 'USER_UPDATED'
        ) {
          return prevUser
        }
        return nextUser
      })

      if (!nextUser) {
        setProfile(null)
      } else if (event === 'SIGNED_IN' || event === 'USER_UPDATED') {
        await loadProfile(nextUser)
      }
      setIsLoading(false)
    })

    // 3. Revalidação silenciosa ao retornar foco para a aba
    const handleVisibilityOrFocus = () => {
      if (typeof document !== 'undefined' && document.visibilityState === 'hidden') return
      if (!lastUserIdRef.current) return
      void revalidateSession()
    }

    document.addEventListener('visibilitychange', handleVisibilityOrFocus)
    window.addEventListener('focus', handleVisibilityOrFocus)

    return () => {
      isMounted = false
      subscription.unsubscribe()
      document.removeEventListener('visibilitychange', handleVisibilityOrFocus)
      window.removeEventListener('focus', handleVisibilityOrFocus)
    }
  }, [loadProfile, revalidateSession])

  useEffect(() => {
    if (!user) {
      setFontSizePreferenceState('medium')
      document.documentElement.style.removeProperty('font-size')
      return
    }

    const storedPreference = localStorage.getItem(`${FONT_SIZE_STORAGE_PREFIX}${user.id}`)
    const preference = isFontSizePreference(storedPreference) ? storedPreference : 'medium'

    setFontSizePreferenceState(preference)
    document.documentElement.style.fontSize = FONT_SIZE_PIXELS[preference]
  }, [user])

  const handleSetFontSizePreference = (preference: FontSizePreference) => {
    if (!user) return

    setFontSizePreferenceState(preference)
    localStorage.setItem(`${FONT_SIZE_STORAGE_PREFIX}${user.id}`, preference)
    document.documentElement.style.fontSize = FONT_SIZE_PIXELS[preference]
  }

  const refreshProfile = useCallback(async () => {
    if (user) {
      await loadProfile(user)
    }
  }, [user, loadProfile])

  const refreshUser = useCallback(async () => {
    const currentUser = await authService.getCurrentUser()
    if (currentUser) {
      setUser(currentUser)
    }
  }, [])

  const handleSignIn = useCallback(
    async (params: SignInParams) => {
      const previousUserId = lastUserIdRef.current
      const res = await authService.signIn(params)
      if (res.success) {
        if (previousUserId && previousUserId !== res.data.user.id) {
          purgeAllClientCaches(previousUserId)
        }
        lastUserIdRef.current = res.data.user.id
        lastRevalidateAtRef.current = Date.now()
        cashBillsService.clearAllAlertDismissals()
        setUser(res.data.user)
        setSession(res.data.session)
        await loadProfile(res.data.user)
        window.dispatchEvent(new CustomEvent('orcafacil-user-logged-in'))
      }
      return res
    },
    [loadProfile],
  )

  const handleSignUp = useCallback(async (params: SignUpParams) => {
    return authService.signUp(params)
  }, [])

  const handleSignOut = useCallback(async () => {
    const currentUserId = user?.id ?? lastUserIdRef.current
    void userSessionService.clearSession(user?.email || undefined)
    const res = await authService.signOut()
    if (res.success) {
      lastUserIdRef.current = null
      cashBillsService.clearAllAlertDismissals()
      purgeAllClientCaches(currentUserId)
      setUser(null)
      setProfile(null)
      setSession(null)
    }
    return res
  }, [user?.email, user?.id])

  return (
    <AuthContext.Provider
      value={{
        user,
        mustChangePassword: user?.app_metadata?.must_change_password === true,
        profile,
        session,
        isLoading,
        fontSizePreference,
        setFontSizePreference: handleSetFontSizePreference,
        signIn: handleSignIn,
        signUp: handleSignUp,
        signOut: handleSignOut,
        refreshProfile,
        refreshUser,
        revalidateSession,
      }}
    >
      {children}
    </AuthContext.Provider>
  )
}

export function useAuth(): AuthContextType {
  const context = useContext(AuthContext)
  if (!context) {
    throw new Error('useAuth deve ser utilizado dentro de um AuthProvider')
  }
  return context
}
