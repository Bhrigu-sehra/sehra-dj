import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// Relative base so the same build works inside Tauri and when served from any folder on the NAS.
export default defineConfig({
  plugins: [react()],
  base: "./",
  clearScreen: false,
  server: { port: 1420, strictPort: true },
  build: { target: "es2022", outDir: "dist", emptyOutDir: true },
});
