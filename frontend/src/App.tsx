import { useCallback, useEffect, useState } from 'react'
import type { User } from 'oidc-client-ts'
import { cfg, rolesDe, userManager } from './auth'

type Evento = {
  id: string
  nombre: string
  descripcion: string
  fecha: string
  ubicacion: string
  estado: string
}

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
  const [eventos, setEventos] = useState<Evento[] | null>(null)
  const [errorEventos, setErrorEventos] = useState<string | null>(null)
  const [consultando, setConsultando] = useState(false)

  const listarEventos = useCallback(async () => {
    if (!user) return
    setConsultando(true)
    setErrorEventos(null)
    setEventos(null)
    try {
      const r = await fetch(`${cfg.catalogoUrl}/eventos`, {
        headers: { Authorization: `Bearer ${user.access_token}` },
      })
      if (!r.ok) throw new Error(`HTTP ${r.status}`)
      const datos: { eventos: Evento[] } = await r.json()
      if (!Array.isArray(datos.eventos)) throw new Error('Respuesta inesperada')
      setEventos(datos.eventos)
    } catch (e) {
      setErrorEventos('No se pudo consultar el Catálogo: ' + (e as Error).message)
    } finally {
      setConsultando(false)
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
          <button onClick={listarEventos} disabled={consultando}>{consultando ? 'Consultando…' : 'Listar eventos'}</button>
          <button onClick={() => userManager.signoutRedirect()}>Cerrar sesión</button>
          {errorEventos && <p role="alert">{errorEventos}</p>}
          {eventos && (
            <section aria-labelledby="titulo-eventos" className="eventos">
              <h2 id="titulo-eventos">Eventos</h2>
              {eventos.length === 0 ? <p>No hay eventos disponibles.</p> : (
                <div className="tabla-contenedor">
                  <table>
                    <thead><tr><th>Nombre</th><th>Fecha</th><th>Ubicación</th><th>Estado</th></tr></thead>
                    <tbody>
                      {eventos.map((evento) => (
                        <tr key={evento.id}>
                          <td>{evento.nombre}</td>
                          <td>{new Date(evento.fecha).toLocaleString('es-GT', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'America/Guatemala' })}</td>
                          <td>{evento.ubicacion}</td>
                          <td>{evento.estado === 'ACTIVO' ? 'Activo' : evento.estado === 'CANCELADO' ? 'Cancelado' : evento.estado}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </section>
          )}
        </>
      ) : (
        <button onClick={() => userManager.signinRedirect()}>Iniciar sesión con Keycloak</button>
      )}
    </main>
  )
}
