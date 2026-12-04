<script setup lang="ts">
/* A report body or reply, as written.
 *
 * Rendered as text, never as markup: every word of it was typed by a player.
 * Links are picked out and emitted as real elements rather than by building a
 * string of HTML, so there is no path from what someone writes to something the
 * browser will run.
 *
 * No markdown, with one exception: a line opened with `>` reads as a quotation
 * everywhere people write, and replies here are already written that way, so
 * such a run of lines is set off as a quote. Only the marker is consumed; the
 * words inside it are still drawn as text, link by link, like any other line.
 * Nothing else in a body is interpreted, and the imported GitHub bodies carry
 * some markdown that shows through as the characters it is, which is the honest
 * reading of a plain-text field.
 *
 * An image this site stored is the other exception, and it is still not markup:
 * the address is matched against where uploads go, and nothing else is ever
 * drawn in place -- see `@/reportImages`.
 */
import { computed } from 'vue'
import { isLink, isReportImage, REPORT_URL_PATTERN } from '@/reportImages'

const props = defineProps<{ text: string }>()

type Piece = { kind: 'text' | 'link' | 'image'; value: string }

/* A run of lines quoted to the same depth, or a run of unquoted ones. Depth is
 * flattened to a number rather than nested blocks: the indent is drawn from it,
 * which is all the nesting a reader needs, and the template stays a flat list
 * instead of a component that renders itself. */
type Block = { depth: number; pieces: Piece[] }

/* `> ` as people type it, including the `>>` of a quote inside a quote and the
 * few spaces an editor may have left in front. */
const QUOTE_MARKER = /^ {0,3}>[ \t]?/

const MAX_QUOTE_DEPTH = 4

const strip = (line: string): { depth: number; rest: string } => {
  let depth = 0
  let rest = line
  while (depth < MAX_QUOTE_DEPTH && QUOTE_MARKER.test(rest)) {
    rest = rest.replace(QUOTE_MARKER, '')
    depth += 1
  }
  return { depth, rest }
}

const piecesOf = (text: string): Piece[] =>
  text
    .split(REPORT_URL_PATTERN)
    .filter((part) => part !== '')
    .map((part) => ({
      kind: isReportImage(part) ? 'image' : isLink(part) ? 'link' : 'text',
      value: part,
    }))

const blocks = computed<Block[]>(() => {
  const runs: { depth: number; lines: string[] }[] = []

  for (const line of props.text.split('\n')) {
    const { depth, rest } = strip(line)
    const open = runs[runs.length - 1]
    if (open && open.depth === depth) open.lines.push(rest)
    else runs.push({ depth, lines: [rest] })
  }

  /* The blank line somebody left before or after a quotation separated it from
     the text around it; the blocks do that now, so it would read as a hole. One
     that is interior to a run is theirs and is kept. */
  const trimmed = runs.map(({ depth, lines }, index) => {
    const body = [...lines]
    if (index > 0) while (body.length > 0 && body[0].trim() === '') body.shift()
    if (index < runs.length - 1) while (body.length > 0 && body[body.length - 1].trim() === '') body.pop()
    return { depth, text: body.join('\n') }
  })

  return trimmed
    .filter(({ text }) => text !== '')
    .map(({ depth, text }) => ({ depth, pieces: piecesOf(text) }))
})
</script>

<template>
  <div class="report-text">
    <component
      :is="block.depth > 0 ? 'blockquote' : 'div'"
      v-for="(block, blockIndex) in blocks"
      :key="blockIndex"
      class="block"
      :class="{ quote: block.depth > 0 }"
      :style="block.depth > 1 ? { marginInlineStart: `${(block.depth - 1) * 12}px` } : undefined"
    >
      <template v-for="(piece, index) in block.pieces" :key="index">
        <!-- Full size in a new tab, since a screenshot is shown here at whatever
             width the column has and the detail is usually the point. -->
        <a
          v-if="piece.kind === 'image'"
          class="shot"
          :href="piece.value"
          rel="noreferrer noopener"
          target="_blank"
        ><img :src="piece.value" :alt="$t('reports.image.attached')" loading="lazy" /></a>
        <a
          v-else-if="piece.kind === 'link'"
          :href="piece.value"
          rel="noreferrer noopener"
          target="_blank"
        >{{ piece.value }}</a>
        <template v-else>{{ piece.value }}</template>
      </template>
    </component>
  </div>
</template>

<style scoped>
.report-text {
  line-height: 1.55;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
}

/* The blocks carry the spacing between them, so the text itself keeps every
   newline it was written with. */
.block + .block {
  margin-top: 8px;
}

/* A quotation reads as somebody else's words: stepped back in color, with the
   rule down its side doing the work the `>` did in the source. */
.quote {
  border-inline-start: 3px solid color-mix(in srgb, var(--guardian) 55%, var(--box-border));
  color: color-mix(in srgb, var(--text) 68%, var(--background));
  margin: 0;
  padding: 2px 0 2px 10px;
}

a {
  color: var(--guardian);
  text-decoration: underline;
  text-underline-offset: 2px;
}

/* A block, not a word in the sentence: an image on the text's own baseline
   drags the line it sits on to its full height. */
.shot {
  display: block;
  margin: 8px 0;
  max-width: 100%;
  width: fit-content;
}

.shot img {
  border: 1px solid var(--box-border);
  border-radius: 5px;
  display: block;
  max-height: 420px;
  max-width: 100%;
  object-fit: contain;
}
</style>
