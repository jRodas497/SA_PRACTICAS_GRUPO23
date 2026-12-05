import { useCallback, useEffect, useState } from 'react'
import type { User } from 'oidc-client-ts'
import { cfg, rolesDe, userManager } from './auth'

// Evita procesar dos veces el callback (StrictMode ejecuta los efectos dos veces en desarrollo).
let callbackEnCurso: Promise<User | undefined> | null = null

function useSesion() {
  const [user, setUser] = useState<User | null>(null)
  const [mensaje, setMensaje] = useState('')
  const [cargando, setCargando] = useState(true)

  useEffect(() => {
    const ev = userManager.events
    const cargado = (u: User) => setUser(u)
    const descargado = () => setUser(null)
    const error = () => {
      setUser(null)
      setMensaje('La sesión expiró; inicia sesión de nuevo.')
    }
    ev.addUserLoaded(cargado)
    ev.addUserUnloaded(descargado)
    ev.addSilentRenewError(error)

    const p = new URLSearchParams(window.location.search)
    ;(async () => {
      try {
        if (p.has('error')) {
          setMensaje('Error de autenticación: ' + p.get('error'))
        } else if (p.has('code') && p.has('state')) {
          callbackEnCurso ??= userManager.signinCallback()
          const u = await callbackEnCurso
          if (u) setUser(u)
        } else if (p.has('state')) {
          // Retorno de cierre de sesión (post_logout_redirect_uri)
          await userManager.signoutCallback().catch(() => undefined)
        }
      } catch (e) {
        setMensaje('Error: ' + (e as Error).message)
      } finally {
        if (window.location.search) window.history.replaceState({}, '', '/')
        setCargando(false)
      }
    })()

    return () => {
      ev.removeUserLoaded(cargado)
      ev.removeUserUnloaded(descargado)
      ev.removeSilentRenewError(error)
    }
  }, [])

  return { user, mensaje, cargando }
}

function useSegundosRestantes(user: User | null) {
  const [s, setS] = useState(0)
  useEffect(() => {
    if (!user) return
    const tick = () => setS(Math.max(0, (user.expires_at ?? 0) - Math.floor(Date.now() / 1000)))
    tick()
    const t = setInterval(tick, 1000)
    return () => clearInterval(t)
  }, [user])
  return s
}

export default function App() {
  const { user, mensaje, cargando } = useSesion()
  const restantes = useSegundosRestantes(user)
  const [salida, setSalida] = useState<string | null>(null)

  const listarEventos = useCallback(async () => {
    if (!user) return
    try {
      const r = await fetch(`${cfg.catalogoUrl}/eventos`, {
        headers: { Authorization: `Bearer ${user.access_token}` },
      })
      setSalida(`HTTP ${r.status}\n${await r.text()}`)
    } catch (e) {
      setSalida('No se pudo consultar el Catálogo: ' + (e as Error).message)
    }
  }, [user])

  if (cargando) {
    return (
      <main>
        <p role="status">Cargando…</p>
      </main>
    )
  }

  return (
    <main>
      <h1>Ticketera — Identidad</h1>
      <p>
        El inicio de sesión lo aloja Keycloak (Authorization Code + PKCE S256). Esta página no
        maneja contraseñas.
      </p>
      <p role="status">{user ? 'Sesión activa.' : mensaje || 'Sin sesión.'}</p>
      {user ? (
        <>
          <dl>
            <dt>Usuario</dt>
            <dd>{String(user.profile.preferred_username ?? user.profile.sub)}</dd>
            <dt>Roles</dt>
            <dd>{rolesDe(user.access_token).join(', ') || '(ninguno)'}</dd>
            <dt>Sesión</dt>
            <dd>activa (renovación automática antes de vencer)</dd>
            <dt>Expira en</dt>
            <dd>{restantes} s</dd>
          </dl>
          <button onClick={listarEventos}>Listar eventos</button>
          <button onClick={() => userManager.signoutRedirect()}>Cerrar sesión</button>
          {salida && <pre>{salida}</pre>}
        </>
      ) : (
        <button onClick={() => userManager.signinRedirect()}>Iniciar sesión con Keycloak</button>
      )}
    </main>
  )
}
