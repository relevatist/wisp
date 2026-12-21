import { defineConfig, passthroughImageService } from "astro/config";

export default defineConfig({
  site: "https://wisp.email",
  output: "static",
  image: {
    service: passthroughImageService(),
  },
});
