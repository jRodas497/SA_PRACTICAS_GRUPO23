import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// El puerto 3000 coincide con el redirect URI de `ticketera-web` en el realm.
export default defineConfig({
  plugins: [react()],
  server: { port: 3000, strictPort: true, host: true },
})
