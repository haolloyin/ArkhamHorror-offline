<script setup lang="ts">
/* A report body or reply, as written.
 *
 * Rendered as text, never as markup: every word of it was typed by a player.
 * Links are picked out and emitted as real elements rather than by building a
 * string of HTML, so there is no path from what someone writes to something the
 * browser will run.
 *
 * No markdown. The imported GitHub bodies carry some, and it shows through as
 * the characters it is, which is the honest reading of a plain-text field.
 *
 * An image this site stored is the one exception, and it is still not markup:
 * the address is matched against where uploads go, and nothing else is ever
 * drawn in place -- see `@/reportImages`.
 */
import { computed } from 'vue'
import { isLink, isReportImage, REPORT_URL_PATTERN } from '@/reportImages'

const props = defineProps<{ text: string }>()

type Piece = { kind: 'text' | 'link' | 'image'; value: string }

const kindOf = (part: string): Piece['kind'] => {
  if (isReportImage(part)) return 'image'
  return isLink(part) ? 'link' : 'text'
}

const pieces = computed<Piece[]>(() =>
  props.text
    .split(REPORT_URL_PATTERN)
    .filter((part) => part !== '')
    .map((part) => ({ kind: kindOf(part), value: part })),
)
</script>

<template>
  <div class="report-text">
    <template v-for="(piece, index) in pieces" :key="index">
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
  </div>
</template>

<style scoped>
.report-text {
  line-height: 1.55;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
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
