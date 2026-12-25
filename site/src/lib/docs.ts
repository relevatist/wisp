import type { CollectionEntry } from "astro:content";

export type DocSectionId = "tutorials" | "how-to" | "reference" | "explanation";

export type DocEntry = CollectionEntry<"docs">;

export interface DocSectionMeta {
  id: DocSectionId;
  title: string;
  label: string;
  orientation: string;
  description: string;
  iconPaths: readonly string[];
}

export const DOC_SECTIONS: Record<DocSectionId, DocSectionMeta> = {
  tutorials: {
    id: "tutorials",
    title: "Tutorials",
    label: "tutorial",
    orientation: "Learning-oriented",
    description: "Step-by-step lessons for building and setting up Wisp.",
    iconPaths: ["M4 20h5v-5h5v-5h6"],
  },
  "how-to": {
    id: "how-to",
    title: "How-to guides",
    label: "how-to",
    orientation: "Task-oriented",
    description: "Directions for specific maintenance and workflow tasks.",
    iconPaths: ["M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01"],
  },
  reference: {
    id: "reference",
    title: "Reference",
    label: "reference",
    orientation: "Information-oriented",
    description:
      "Descriptions of keyboard shortcuts, storage paths, privacy defaults, and troubleshooting.",
    iconPaths: [
      "M4 5a2 2 0 0 1 2-2h13v16H6a2 2 0 0 0-2 2z",
      "M4 21a2 2 0 0 1 2-2h13",
    ],
  },
  explanation: {
    id: "explanation",
    title: "Explanation",
    label: "explanation",
    orientation: "Understanding-oriented",
    description: "Background and reasoning behind how Wisp works.",
    iconPaths: [
      "M9 18h6M10 21h4",
      "M12 3a6 6 0 0 0-3.5 10.9c.6.5 1 1.2 1 2.1h5c0-.9.4-1.6 1-2.1A6 6 0 0 0 12 3z",
    ],
  },
};

export const SECTION_ORDER: readonly DocSectionId[] = [
  "tutorials",
  "how-to",
  "reference",
  "explanation",
];

export function getDocSection(entry: DocEntry): DocSectionId {
  const section = entry.id.split("/")[0];
  if (
    section === "tutorials" ||
    section === "how-to" ||
    section === "reference" ||
    section === "explanation"
  ) {
    return section;
  }
  throw new Error(`Unexpected documentation section for entry "${entry.id}"`);
}

export function getDocUrl(entry: DocEntry): string {
  return `/docs/${entry.id}/`;
}

export function sortDocs(entries: readonly DocEntry[]): DocEntry[] {
  return [...entries].sort((a, b) => {
    const orderA = a.data.order ?? Number.MAX_SAFE_INTEGER;
    const orderB = b.data.order ?? Number.MAX_SAFE_INTEGER;
    if (orderA !== orderB) return orderA - orderB;
    return a.data.title.localeCompare(b.data.title);
  });
}

export interface GroupedDocs {
  section: DocSectionMeta;
  entries: DocEntry[];
}

export function groupDocs(
  entries: readonly DocEntry[],
  sectionOrder: readonly DocSectionId[] = SECTION_ORDER,
): GroupedDocs[] {
  const buckets = new Map<DocSectionId, DocEntry[]>();
  for (const id of sectionOrder) {
    buckets.set(id, []);
  }
  for (const entry of entries) {
    const sectionId = getDocSection(entry);
    const bucket = buckets.get(sectionId);
    if (bucket) {
      bucket.push(entry);
    }
  }
  return sectionOrder
    .map((id) => ({
      section: DOC_SECTIONS[id],
      entries: sortDocs(buckets.get(id) ?? []),
    }))
    .filter((group) => group.entries.length > 0);
}

export function flattenGroupedDocs(groups: readonly GroupedDocs[]): DocEntry[] {
  return groups.flatMap((group) => group.entries);
}
