import { InMemoryWebStorage, UserManager, WebStorageStateStore } from 'oidc-client-ts'

interface AppConfig {
  keycloakUrl: string
  realm: string
  clientId: string
  catalogoUrl: string
}

declare global {
  interface Window {
    APP_CONFIG: AppConfig
  }
}

// Configuración pública cargada desde /config.js (sin secretos).
export const cfg = window.APP_CONFIG
const redirect = window.location.origin + '/'

// Authorization Code + PKCE S256 (oidc-client-ts lo aplica con response_type=code).
// Los tokens viven solo en memoria; el state/verifier de la redirección usa sessionStorage.
export const userManager = new UserManager({
  authority: `${cfg.keycloakUrl}/realms/${cfg.realm}`,
  client_id: cfg.clientId,
  redirect_uri: redirect,
  post_logout_redirect_uri: redirect,
  response_type: 'code',
  scope: 'openid',
  loadUserInfo: false,
  userStore: new WebStorageStateStore({ store: new InMemoryWebStorage() }),
  automaticSilentRenew: true, // renueva con refresh_token antes de vencer
  accessTokenExpiringNotificationTimeInSeconds: 30,
})

const ROLES = ['comprador', 'organizador', 'administrador']

export function rolesDe(accessToken: string): string[] {
  const payload = accessToken.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')
  const claims = JSON.parse(atob(payload)) as { realm_access?: { roles?: string[] } }
  return (claims.realm_access?.roles ?? []).filter((r) => ROLES.includes(r))
}
