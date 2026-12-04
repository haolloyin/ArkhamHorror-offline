<script setup lang="ts">
/* The home feed's pointer to the other game: Arkham Horror third edition, the
 * board game, which runs on this same server behind its own engine and its own
 * frontend (see docs/third-edition.md).
 *
 * It is a different app on a different host, so this is a plain link out rather
 * than a route -- but not a link to a stranger's site: the two share accounts,
 * one `arkham-token` cookie on the parent domain and one user table, so someone
 * who is signed in here arrives there signed in. That is the whole reason the
 * panel is worth drawing, and the reason it is shown only to signed-in players:
 * a signed-out visitor who clicked it would land on 3ed's "sign in on the main
 * site" screen and have to come back here anyway. The panel does not say any
 * of that: the title and the button are the whole of it, and what third edition
 * is can be found out on the other side of the link.
 *
 * Which origin -- and whether there is a link at all -- comes from
 * `/site-settings` (THIRD_EDITION_URL), as the Discord invite does. A
 * deployment that does not serve 3ed renders nothing, which covers development
 * and the offline package, and means 3ed can stay unlinked while it is still
 * being tested without that being a property of this code.
 *
 * It sits last in the column, after the Community panel: a second game is an
 * aside next to an announcement or a reply waiting on one of your reports.
 */
import { computed } from 'vue'
import { storeToRefs } from 'pinia'
import { useSiteSettingsStore } from '@/stores/site_settings'
import { useUserStore } from '@/stores/user'
import FeedPanel from '@/components/FeedPanel.vue'

const { thirdEditionUrl } = storeToRefs(useSiteSettingsStore())
const { currentUser } = storeToRefs(useUserStore())

/* `/site-settings` is fetched after mount, so this is null on the first paint of
 * a cold load and the panel appears a moment later -- the same way round as the
 * Community panel, and better than a link that is briefly there and then is not. */
const url = computed(() => (currentUser.value && thirdEditionUrl.value) || null)
</script>

<template>
  <FeedPanel v-if="url" :title="$t('home.thirdEdition.title')" icon="dice-d20">
    <a class="visit" :href="url" target="_blank" rel="noopener noreferrer">
      <font-awesome-icon icon="external-link" />
      {{ $t('home.thirdEdition.visit') }}
    </a>
  </FeedPanel>
</template>

<style scoped>
/* Neutral chrome, the home page's own `.secondary-cta` treatment, rather than a
   brand colour as the Discord invite wears or a highlight from the board's
   palette: magenta means the game is waiting on a choice from you, and an
   optional link off to another game must not compete with that. */
.visit {
  align-items: center;
  background: transparent;
  border: 1px solid var(--box-border);
  border-radius: 3px;
  color: var(--title);
  display: inline-flex;
  font-size: 0.82em;
  font-weight: 700;
  gap: 6px;
  letter-spacing: 0.04em;
  opacity: 0.8;
  padding: 8px 12px;
  text-decoration: none;
  text-transform: uppercase;
}

.visit:hover {
  background: rgba(255, 255, 255, 0.06);
  opacity: 1;
}
</style>
