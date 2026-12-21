import path from "node:path";
import { fileURLToPath } from "node:url";
import { satteri } from "@astrojs/markdown-satteri";
import { defineConfig, passthroughImageService } from "astro/config";

const docsRoot = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../docs",
);
const validSections = new Set([
  "tutorials",
  "how-to",
  "reference",
  "explanation",
]);

function rewriteDocLinksPlugin() {
  return {
    name: "rewrite-doc-links",
    link(node, ctx) {
      const rawUrl = node.url;
      if (
        !rawUrl ||
        rawUrl.startsWith("#") ||
        rawUrl.startsWith("//") ||
        /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(rawUrl)
      ) {
        return;
      }

      const match = /^([^?#]+)(\?[^#]*)?(#.*)?$/.exec(rawUrl);
      if (!match) return;

      const [, pathname, search = "", hash = ""] = match;
      if (!pathname?.endsWith(".md")) return;

      if (!ctx.fileURL) return;
      const currentDir = path.dirname(fileURLToPath(ctx.fileURL));
      const resolved = path.resolve(currentDir, pathname);
      const relative = path.relative(docsRoot, resolved).replace(/\\/g, "/");
      if (relative.startsWith("..") || path.isAbsolute(relative)) return;

      const slug = relative.slice(0, -3);
      const section = slug.split("/")[0];
      if (!section || !validSections.has(section)) return;

      ctx.setField(node, "url", `/docs/${slug}/${search}${hash}`);
    },
  };
}

function tableHeaderScopePlugin() {
  return {
    name: "table-header-scope",
    element: {
      filter: ["th"],
      visit(node, ctx) {
        if (!node.properties?.scope) {
          ctx.setProperty(node, "scope", "col");
        }
      },
    },
  };
}

function tableWrapPlugin() {
  return {
    name: "table-wrap",
    element: {
      filter: ["table"],
      visit(node, ctx) {
        ctx.wrapNode(node, {
          type: "element",
          tagName: "div",
          properties: { className: ["doc-table-wrap"] },
          children: [],
        });
      },
    },
  };
}

export default defineConfig({
  site: "https://wisp.email",
  output: "static",
  image: {
    service: passthroughImageService(),
  },
  markdown: {
    processor: satteri({
      mdastPlugins: [rewriteDocLinksPlugin],
      hastPlugins: [tableHeaderScopePlugin, tableWrapPlugin],
    }),
    shikiConfig: {
      themes: {
        light: "github-light",
        dark: "github-dark",
      },
      defaultColor: false,
    },
  },
});
