import { createRouter, createWebHashHistory } from 'vue-router'
import LobbyScreen from '@/views/LobbyScreen.vue'
import TableScreen from '@/views/TableScreen.vue'

export const router = createRouter({
  history: createWebHashHistory(),
  routes: [
    { path: '/', component: LobbyScreen },
    { path: '/tables/:id', component: TableScreen, props: true },
    /* The tracker. The reports themselves live on the main site and are
       shared with the card game -- these pages are a window onto the ones
       filed here, so a player does not leave to find out what came of a bug
       they reported from a table. Lazy: most sessions never open them. */
    { path: '/reports', component: () => import('@/views/ReportsScreen.vue') },
    { path: '/reports/:number', component: () => import('@/views/ReportScreen.vue') },
    { path: '/:pathMatch(.*)*', redirect: '/' },
  ],
})
