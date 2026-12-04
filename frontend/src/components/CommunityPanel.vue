<script setup lang="ts">
/* The home feed's standing invitation to the community Discord.
 *
 * Unlike the other two panels this one has no feed behind it -- there is nothing
 * to count and nothing that expires. That is the point: a player who wants to
 * ask a question, report something odd or find other people to play with has
 * somewhere to go, and the only page they reliably pass through is this one. It
 * sits last in the column so that actual news -- an announcement, or a reply on
 * one of their reports -- is still what they read first.
 *
 * The invite itself is a deployment's own link, not anything about the game, so
 * it comes from `/site-settings` (DISCORD_INVITE_URL) rather than living in the
 * source. A deployment with none set -- development and the offline package, by
 * default -- renders no panel at all, so the column falls back to whatever news
 * there is.
 */
import { computed } from 'vue'
import { storeToRefs } from 'pinia'
import { useSiteSettingsStore } from '@/stores/site_settings'
import FeedPanel from '@/components/FeedPanel.vue'

const { discordInviteUrl } = storeToRefs(useSiteSettingsStore())

/* `/site-settings` is fetched after mount, so this is null on the first paint
 * of a cold load and the panel appears a moment later. Better that way round
 * than a button that is briefly there and then is not. */
const invite = computed(() => discordInviteUrl.value || null)
</script>

<template>
  <FeedPanel v-if="invite" :title="$t('home.community.title')" :icon="['fab', 'discord']">
    <p>{{ $t('home.community.body') }}</p>
    <a class="invite" :href="invite" target="_blank" rel="noopener noreferrer">
      <font-awesome-icon :icon="['fab', 'discord']" />
      {{ $t('home.community.join') }}
    </a>
  </FeedPanel>
</template>

<style scoped>
p {
  color: var(--text);
  font-size: 0.85em;
  margin: 0 0 10px;
}

/* Discord's own blurple rather than one of the game's highlight colours: this is
   a link off the site, not something the game is waiting on. */
.invite {
  align-items: center;
  background: #5865f2;
  border-radius: 3px;
  color: white;
  display: inline-flex;
  font-size: 0.82em;
  font-weight: 700;
  gap: 6px;
  letter-spacing: 0.04em;
  padding: 8px 12px;
  text-decoration: none;
  text-transform: uppercase;
}

.invite:hover {
  background: #4752c4;
}
</style>
