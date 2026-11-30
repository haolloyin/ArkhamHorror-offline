import { defineStore } from 'pinia'
import api from '@/api';
import { setMaintenance } from '@/maintenance';

export interface SiteSettings {
  assetHost: string
  /* The server is closed to new accounts (INVITE_ONLY). Starts false because
   * /site-settings is fetched after mount: the sign-up link is shown until the
   * server says otherwise, and POST /register refuses regardless, so the worst
   * case is a link that disappears a moment later rather than a form that
   * silently fails. */
  inviteOnly: boolean
  /* The community Discord invite, or null where the deployment has not set one
   * -- development and the offline package, by default. A deployment's own link
   * rather than anything about the game, so it is configuration the server
   * hands over and not a constant in the source. Null leaves the home page's
   * Community panel out entirely. */
  discordInviteUrl: string | null
  /* Where the third edition app is served, or null on a deployment that does
   * not serve it -- development and the offline package, by default. Its own
   * setting rather than a constant here so that whether the two games link to
   * each other is a deployment's choice; null leaves the home page's Third
   * Edition panel out entirely. */
  thirdEditionUrl: string | null
}

const cdnUrl = "https://assets.arkhamhorror.app"
export const baseUrl = import.meta.env.VITE_ASSET_HOST !== undefined ? import.meta.env.VITE_ASSET_HOST : cdnUrl

export const useSiteSettingsStore = defineStore("site_settings", {
  state: () => ({
    assetHost: baseUrl,
    inviteOnly: false,
    discordInviteUrl: null,
    thirdEditionUrl: null,
  } as SiteSettings),

  getters: {
    getAssetHost(state) {
      return state.assetHost
    }
  },

  actions: {
    async init() {
      //const assetHost = localStorage.getItem('asset-host');
      // if (assetHost !== null && assetHost !== undefined) {
      //   this.assetHost = assetHost
      // } else {
        const result = await api.get('/site-settings')
        if (result.status === 200) {
          this.assetHost = result.data.assetHost ?? baseUrl
          this.inviteOnly = result.data.inviteOnly === true
          this.discordInviteUrl = result.data.discordInviteUrl ?? null
          this.thirdEditionUrl = result.data.thirdEditionUrl ?? null
          // This endpoint stays open during a maintenance window (it reads no
          // database), so it is how a cold load learns the site is down --
          // the 503 interceptor only fires on calls that were refused.
          setMaintenance(result.data.maintenance === true)
          //localStorage.setItem('asset-host', this.assetHost)
        } else {
          this.assetHost = baseUrl
          this.inviteOnly = false
          this.discordInviteUrl = null
          this.thirdEditionUrl = null
          //localStorage.setItem('asset-host', baseUrl)
        }
      //}
    }
  }
})
