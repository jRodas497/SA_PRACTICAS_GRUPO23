import { useCallback, useEffect, useState } from 'react'
import type { FormEvent } from 'react'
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
  const roles = user ? rolesDe(user.access_token) : []
  const puedeCrear = roles.includes('organizador') || roles.includes('administrador')
  const puedeCancelar = roles.includes('administrador')
  const [eventos, setEventos] = useState<Evento[] | null>(null)
  const [detalle, setDetalle] = useState<Evento | null>(null)
  const [aviso, setAviso] = useState('')
  const [errorEventos, setErrorEventos] = useState('')
  const [ocupado, setOcupado] = useState(false)
  const [nombre, setNombre] = useState('')
  const [descripcion, setDescripcion] = useState('')
  const [fecha, setFecha] = useState('')
  const [ubicacion, setUbicacion] = useState('')

  const solicitar = useCallback(async (ruta: string, opciones: RequestInit = {}) => {
    if (!user) throw new Error('Inicia sesión de nuevo.')
    const headers = new Headers(opciones.headers)
    headers.set('Authorization', `Bearer ${user.access_token}`)
    const respuesta = await fetch(`${cfg.catalogoUrl}${ruta}`, { ...opciones, headers })
    if (!respuesta.ok) {
      if (respuesta.status === 401) throw new Error('Tu sesión no es válida o expiró. Inicia sesión de nuevo.')
      if (respuesta.status === 403) throw new Error('Tu usuario no tiene permiso para esta acción.')
      if (respuesta.status === 404) throw new Error('El evento ya no existe.')
      if (respuesta.status === 400) throw new Error('Revisa los datos del evento.')
      throw new Error(`El Catálogo respondió HTTP ${respuesta.status}.`)
    }
    return respuesta.json()
  }, [user])

  const ejecutar = async (accion: () => Promise<void>) => {
    setOcupado(true)
    setAviso('')
    setErrorEventos('')
    try { await accion() }
    catch (e) { setErrorEventos(e instanceof Error ? e.message : 'No se pudo completar la solicitud.') }
    finally { setOcupado(false) }
  }

  const cargarLista = async () => {
    const datos: { eventos: Evento[] } = await solicitar('/eventos')
    if (!Array.isArray(datos.eventos)) throw new Error('El Catálogo devolvió una respuesta inesperada.')
    setEventos(datos.eventos)
  }

  const crearEvento = (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault()
    if (!nombre.trim() || !ubicacion.trim() || !fecha) {
      setErrorEventos('Completa el nombre, la fecha y la ubicación.')
      return
    }
    void ejecutar(async () => {
      // La fecha del formulario se interpreta en la hora local de Guatemala (UTC-06:00).
      const instante = new Date(`${fecha}:00-06:00`)
      if (Number.isNaN(instante.getTime())) throw new Error('Revisa la fecha del evento.')
      const creado: Evento = await solicitar('/eventos', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ nombre: nombre.trim(), descripcion: descripcion.trim(), fecha: instante.toISOString(), ubicacion: ubicacion.trim() }),
      })
      setNombre(''); setDescripcion(''); setFecha(''); setUbicacion('')
      setDetalle(creado)
      try { await cargarLista(); setAviso('Evento creado correctamente.') }
      catch { setAviso('Evento creado. No se pudo actualizar la lista; vuelve a consultarla.') }
    })
  }

  const verEvento = (id: string) => void ejecutar(async () => {
    setDetalle(await solicitar(`/eventos/${encodeURIComponent(id)}`) as Evento)
  })

  const cancelarEvento = (evento: Evento) => {
    if (!window.confirm(`¿Cancelar el evento “${evento.nombre}”?`)) return
    void ejecutar(async () => {
      const cancelado: Evento = await solicitar(`/eventos/${encodeURIComponent(evento.id)}/cancelar`, { method: 'PATCH' })
      setDetalle(cancelado)
      try { await cargarLista(); setAviso('Evento cancelado correctamente.') }
      catch { setAviso('Evento cancelado. No se pudo actualizar la lista; vuelve a consultarla.') }
    })
  }

  const formatoFecha = (valor: string) => new Date(valor).toLocaleString('es-GT', {
    dateStyle: 'medium', timeStyle: 'short', timeZone: 'America/Guatemala',
  })
  const estado = (valor: string) => valor === 'ACTIVO' ? 'Activo' : valor === 'CANCELADO' ? 'Cancelado' : valor

  if (cargando) return <main><p role="status">Cargando…</p></main>

  return (
    <main>
      <h1>Ticketera — Identidad</h1>
      <p>El inicio de sesión lo aloja Keycloak (Authorization Code + PKCE S256). Esta página no maneja contraseñas.</p>
      <p role="status">{user ? 'Sesión activa.' : mensaje || 'Sin sesión.'}</p>
      {user ? (
        <>
          <dl>
            <dt>Usuario</dt><dd>{String(user.profile.preferred_username ?? user.profile.sub)}</dd>
            <dt>Roles</dt><dd>{roles.join(', ') || '(ninguno)'}</dd>
            <dt>Sesión</dt><dd>activa (renovación automática antes de vencer)</dd>
            <dt>Expira en</dt><dd>{restantes} s</dd>
          </dl>
          <button onClick={() => void ejecutar(cargarLista)} disabled={ocupado}>{ocupado ? 'Procesando…' : 'Listar eventos'}</button>
          <button onClick={() => userManager.signoutRedirect()}>Cerrar sesión</button>
          {aviso && <p role="status">{aviso}</p>}
          {errorEventos && <p role="alert">{errorEventos}</p>}

          {puedeCrear && (
            <section aria-labelledby="titulo-crear" className="eventos">
              <h2 id="titulo-crear">Crear evento</h2>
              <form onSubmit={crearEvento} className="formulario-evento">
                <label>Nombre <input required value={nombre} onChange={(e) => setNombre(e.target.value)} /></label>
                <label>Descripción <textarea value={descripcion} onChange={(e) => setDescripcion(e.target.value)} /></label>
                <label>Fecha y hora de Guatemala <input type="datetime-local" required value={fecha} onChange={(e) => setFecha(e.target.value)} /></label>
                <label>Ubicación <input required value={ubicacion} onChange={(e) => setUbicacion(e.target.value)} /></label>
                <button type="submit" disabled={ocupado}>Crear evento</button>
              </form>
            </section>
          )}

          {eventos && (
            <section aria-labelledby="titulo-eventos" className="eventos">
              <h2 id="titulo-eventos">Eventos</h2>
              {eventos.length === 0 ? <p>No hay eventos disponibles.</p> : (
                <div className="tabla-contenedor">
                  <table>
                    <thead><tr><th>Nombre</th><th>Fecha</th><th>Ubicación</th><th>Estado</th><th>Acciones</th></tr></thead>
                    <tbody>{eventos.map((evento) => (
                      <tr key={evento.id}>
                        <td>{evento.nombre}</td><td>{formatoFecha(evento.fecha)}</td><td>{evento.ubicacion}</td><td>{estado(evento.estado)}</td>
                        <td><button disabled={ocupado} onClick={() => verEvento(evento.id)} aria-label={`Ver detalle de ${evento.nombre}`}>Ver detalle</button>
                          {puedeCancelar && evento.estado === 'ACTIVO' && <button disabled={ocupado} onClick={() => cancelarEvento(evento)} aria-label={`Cancelar ${evento.nombre}`}>Cancelar evento</button>}</td>
                      </tr>
                    ))}</tbody>
                  </table>
                </div>
              )}
            </section>
          )}
          {detalle && <section aria-labelledby="titulo-detalle" className="eventos">
            <h2 id="titulo-detalle">Detalle del evento</h2>
            <dl><dt>Nombre</dt><dd>{detalle.nombre}</dd><dt>Descripción</dt><dd>{detalle.descripcion || 'Sin descripción'}</dd>
              <dt>Fecha</dt><dd>{formatoFecha(detalle.fecha)}</dd><dt>Ubicación</dt><dd>{detalle.ubicacion}</dd>
              <dt>Estado</dt><dd>{estado(detalle.estado)}</dd><dt>ID</dt><dd className="evento-id">{detalle.id}</dd></dl>
          </section>}
        </>
      ) : <button onClick={() => userManager.signinRedirect()}>Iniciar sesión con Keycloak</button>}
    </main>
  )
}
