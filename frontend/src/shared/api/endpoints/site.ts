/** What visitors may see: page and feature switches, and maintenance. */

import { get, http } from '../http'

/** The visitor pages that can be hidden (Settings → Visitor pages), in tab order. */
export const SITE_PAGES = ['whatsNew', 'apps', 'youtube', 'about', 'contact'] as const
export type SitePage = (typeof SITE_PAGES)[number]

/**
 * Features visitors can be shown or not: Buy me a coffee and Get updates (header), and Work with me (what I offer, and
 * "A project" on the contact form; off until switched on). Meetings are by invitation: no switch.
 */
export const SITE_FEATURES = ['coffee', 'updates', 'workWithMe'] as const
export type SiteFeature = (typeof SITE_FEATURES)[number]

/** What visitors see. */
export interface SiteStatus {
  pages: Record<SitePage, boolean>
  features: Record<SiteFeature, boolean>
  /** Visitors get the maintenance screen (the signed-in admin still sees the site). */
  maintenance: boolean
  maintenanceMessage: string
  updatedAt: string | null
}

export interface SaveSiteRequest {
  pages?: Partial<Record<SitePage, boolean>>
  features?: Partial<Record<SiteFeature, boolean>>
  maintenance?: boolean
  maintenanceMessage?: string
}

/**
 * How long to wait for /api/site (ms). With the API's server down, the host can take up to a minute to say so (a 502),
 * and visitors would look at placeholders until then: past this, it counts as unreachable (and is asked again).
 */
export const SITE_TIMEOUT_MS = 10_000

export const siteEndpoints = {
  /** Public. Which pages and features visitors see, and whether the site is under maintenance. Gives up after SITE_TIMEOUT_MS. */
  status(signal?: AbortSignal): Promise<SiteStatus> {
    return get<SiteStatus>('/api/site', { signal, timeout: SITE_TIMEOUT_MS })
  },

  /** Admin only. Changes what's given; the rest stays. */
  async save(changes: SaveSiteRequest): Promise<SiteStatus> {
    const response = await http.put<SiteStatus>('/api/site', changes)
    return response.data
  },
}
