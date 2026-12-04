<script setup lang="ts">
/* The box a reply is written in, and the images that go with it.
 *
 * An image can arrive three ways -- dropped on the box, pasted into it, or
 * chosen from the button. The button is not a fallback bolted on afterwards:
 * it is the only one of the three that works on a phone and from a keyboard,
 * the same reason the board's cards carry a menu beside their dragging.
 *
 * What an upload produces is its address, written into the text at the cursor.
 * The text is the whole reply, so an image is taken back out by deleting the
 * line -- there is no attachment list to get out of step with what was
 * actually said.
 */
import { computed, ref } from 'vue'
import { useI18n } from 'vue-i18n'
import * as Api from '@/arkham/api'
import { readImage } from '@/arkham/customCardArt'
import { imagesIn } from '@/reportImages'

const props = defineProps<{
  modelValue: string
  id?: string
  rows?: number
  placeholder?: string
  disabled?: boolean
}>()

const emit = defineEmits<{ 'update:modelValue': [string] }>()

const { t } = useI18n()

const box = ref<HTMLTextAreaElement | null>(null)
const fileInput = ref<HTMLInputElement | null>(null)
const uploading = ref(0)
const failed = ref<string | null>(null)
const over = ref(false)

const attached = computed(() => imagesIn(props.modelValue))

/* A screenshot is read at a width that keeps the text in it legible and is
 * still comfortably under the server's 1MB; `readImage` steps the quality down
 * if a particular image is not. */
const MAX_WIDTH = 1600

/* At the cursor, on a line of its own: the address is a line in the reply, not
 * a word in the middle of a sentence. */
const insert = (url: string) => {
  const el = box.value
  const text = props.modelValue
  const at = el ? el.selectionStart : text.length
  const before = text.slice(0, at).replace(/\s*$/, '')
  const after = text.slice(at).replace(/^\s*/, '')
  const next = `${before}${before ? '\n\n' : ''}${url}${after ? '\n\n' : '\n'}${after}`
  emit('update:modelValue', next)
}

const upload = async (files: File[]) => {
  const images = files.filter((file) => file.type.startsWith('image/'))
  if (images.length === 0) {
    if (files.length > 0) failed.value = t('reports.image.notAnImage')
    return
  }
  failed.value = null
  for (const file of images) {
    uploading.value += 1
    try {
      insert(await Api.uploadReportImage(await readImage(file, MAX_WIDTH)))
    } catch (error) {
      failed.value = error instanceof Error ? error.message : t('reports.image.failed')
    } finally {
      uploading.value -= 1
    }
  }
}

const onDrop = (event: DragEvent) => {
  over.value = false
  const files = [...(event.dataTransfer?.files ?? [])]
  if (files.length > 0) void upload(files)
}

/* A pasted screenshot comes through as a file on the clipboard, which is also
 * how a copied image file arrives -- the same path handles both. Text pasted
 * alongside is left to the textarea. */
const onPaste = (event: ClipboardEvent) => {
  const files = [...(event.clipboardData?.files ?? [])]
  if (files.length === 0) return
  event.preventDefault()
  void upload(files)
}

const onPick = (event: Event) => {
  const input = event.target as HTMLInputElement
  void upload([...(input.files ?? [])])
  // So choosing the same file twice in a row still counts as a change.
  input.value = ''
}

/* Takes the address out of the text, which is the only place it was. */
const remove = (url: string) => {
  emit('update:modelValue', props.modelValue.split(url).join('').replace(/\n{3,}/g, '\n\n').trim())
}
</script>

<template>
  <div class="composer" :class="{ over }">
    <textarea
      :id="id"
      ref="box"
      :value="modelValue"
      :rows="rows ?? 4"
      :placeholder="placeholder"
      :disabled="disabled"
      @input="emit('update:modelValue', ($event.target as HTMLTextAreaElement).value)"
      @paste="onPaste"
      @dragover.prevent="over = true"
      @dragleave="over = false"
      @drop.prevent="onDrop"
    ></textarea>

    <div v-if="attached.length > 0" class="shots">
      <figure v-for="url in attached" :key="url">
        <img :src="url" :alt="$t('reports.image.attached')" />
        <button type="button" :title="$t('reports.image.remove')" @click="remove(url)">
          <font-awesome-icon icon="times" />
        </button>
      </figure>
    </div>

    <div class="tools">
      <button type="button" class="attach" :disabled="disabled" @click="fileInput?.click()">
        <font-awesome-icon icon="image" />
        {{ $t('reports.image.attach') }}
      </button>
      <input
        ref="fileInput"
        type="file"
        accept="image/*"
        multiple
        hidden
        @change="onPick"
      />
      <span v-if="uploading > 0" class="status">{{ $t('reports.image.uploading') }}</span>
      <span v-else-if="failed" class="status error">{{ failed }}</span>
      <span v-else class="status hint">{{ $t('reports.image.hint') }}</span>
    </div>
  </div>
</template>

<style scoped>
.composer {
  display: grid;
  gap: 8px;
}

/* The whole box says it will take the image, not a strip of it: the drop
   target is the textarea, and the outline is how that is visible. */
.composer.over textarea {
  border-color: var(--button-1);
  outline: 2px dashed var(--button-1);
  outline-offset: -4px;
}

textarea {
  background: var(--background-dark);
  border: 1px solid var(--box-border);
  border-radius: 5px;
  color: var(--text);
  font-family: inherit;
  font-size: 1em;
  padding: 10px;
  resize: vertical;
  width: 100%;
}

.shots {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}

figure {
  margin: 0;
  position: relative;
}

figure img {
  border: 1px solid var(--box-border);
  border-radius: 5px;
  display: block;
  height: 72px;
  object-fit: cover;
  width: 72px;
}

figure button {
  align-items: center;
  background: var(--background-dark);
  border: 1px solid var(--box-border);
  border-radius: 50%;
  color: var(--text);
  cursor: pointer;
  display: flex;
  height: 22px;
  justify-content: center;
  padding: 0;
  position: absolute;
  right: -6px;
  top: -6px;
  width: 22px;
}

figure button:hover {
  border-color: var(--survivor);
  color: var(--survivor);
}

.tools {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
}

.attach {
  background: none;
  border: 1px solid var(--box-border);
  border-radius: 5px;
  color: var(--text);
  cursor: pointer;
  font-size: 0.85em;
  padding: 5px 10px;
}

.attach:hover:not(:disabled) {
  border-color: var(--button-1);
  color: var(--button-1);
}

.attach:disabled {
  cursor: default;
  opacity: 0.5;
}

.status {
  font-size: 0.8em;
}

.hint {
  opacity: 0.6;
}

.error {
  color: var(--survivor);
}
</style>
