// @ts-check
import { defineConfig } from 'astro/config';
import react from '@astrojs/react';
import tailwindcss from '@tailwindcss/vite';

// The site is served by GitHub Pages as a project page: https://sergo3030.github.io/socker/
export default defineConfig({
  site: 'https://sergo3030.github.io',
  base: '/socker',
  trailingSlash: 'ignore',
  integrations: [react()],
  vite: {
    plugins: [tailwindcss()],
  },
});
