/* Images attached to a report or a reply.
 *
 * An image is not a field on a reply: it is uploaded on its own and its address
 * goes in the text, like any other link. That keeps a reply the words it holds
 * -- deleting one takes its images out of the conversation with it, and nothing
 * has to be kept in step.
 *
 * Which means the page decides what an address is worth. Only an image this
 * site stored is drawn in place: anything else stays the link somebody typed,
 * because an `<img>` pointed at a stranger's server fetches from it for every
 * reader who opens the page.
 */

/* Where the backend puts them: `/img/reports/<user>/<hash>.<ext>`, relative in
 * development and under the asset host in production. */
const REPORT_IMAGE_PATH = '/img/reports/'

const ASSET_HOSTS = ['assets.arkhamhorror.app']

export const isReportImage = (url: string): boolean => {
  if (url.startsWith(REPORT_IMAGE_PATH)) return true
  try {
    const parsed = new URL(url)
    return ASSET_HOSTS.includes(parsed.hostname) && parsed.pathname.startsWith(REPORT_IMAGE_PATH)
  } catch {
    return false
  }
}

/* Links and our own images, picked out of a body of text. Relative paths are
 * in the pattern as well as absolute URLs, since that is what development
 * stores -- a report written locally reads the same as one written in
 * production. */
export const REPORT_URL_PATTERN = /(https?:\/\/[^\s<>"')\]]+|\/img\/reports\/[^\s<>"')\]]+)/g

export const isLink = (part: string) =>
  part.startsWith('http://') || part.startsWith('https://') || part.startsWith(REPORT_IMAGE_PATH)

/* The images a draft already carries, in the order they appear in it. */
export const imagesIn = (text: string): string[] =>
  (text.match(REPORT_URL_PATTERN) ?? []).filter(isReportImage)
