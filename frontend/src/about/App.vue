<script setup lang="ts">
// 「關於」頁（0128；決策紀錄第 47 條決定一、決定二第 2、4 點）：
// 資料來源（只列地圖上用到的，依資料算；政府資料附完整的顯名聲明）、程式授權（AGPL-3.0-only＋附加條件）、隱私權政策、服務條款。
// 營運者、聯絡信箱、原始碼網址來自部署的環境變數（/api/attribution 的 site），沒設定時寫「尚未設定」
import AppLogo from '@/shared/components/AppLogo.vue'
import { computed, nextTick, onMounted, ref } from 'vue'
import { englishNames, t } from '@/shared/i18n'
import { loadAttribution, OSM_COPYRIGHT_URL, type Attribution } from '@/shared/map/attribution'
import { BASEMAPS } from '@/shared/map/basemap'
import { ogdlNotice, OGDL_URL } from './notice'

/** 隱私權政策、服務條款最後修訂的日期（內容改了要一起改） */
const UPDATED = '2026-11-30'
const AGPL_URL = 'https://www.gnu.org/licenses/agpl-3.0.html'
const THIRD_PARTY_URL = '/third-party-licenses.txt'
/** OSM 標示指引的寫法，各語言相同（不翻譯） */
const OSM_MARK = '© OpenStreetMap'

const data = ref<Attribution | null>(null)
const failed = ref(false)
const english = englishNames()

const operator = computed(() => data.value?.site.operator ?? t('about.notSet'))
const contact = computed(() => data.value?.site.contact ?? t('about.notSet'))
const ogdl = computed(() => (data.value?.sources ?? []).filter((s) => s.license === 'OGDL-Taiwan-1.0'))
const odbl = computed(() => (data.value?.sources ?? []).filter((s) => s.license === 'ODbL-1.0'))

const SECTIONS = ['sources', 'license', 'privacy', 'terms'] as const
const sectionTitle: Record<(typeof SECTIONS)[number], string> = {
  sources: t('about.nav.sources'), license: t('about.nav.license'), privacy: t('about.nav.privacy'), terms: t('about.nav.terms'),
}
const PRIVACY = [
  ['about.privacy.purpose', 'about.privacy.purposeText'],
  ['about.privacy.categories', 'about.privacy.categoriesText'],
  ['about.privacy.period', 'about.privacy.periodText'],
  ['about.privacy.area', 'about.privacy.areaText'],
  ['about.privacy.recipients', 'about.privacy.recipientsText'],
  ['about.privacy.method', 'about.privacy.methodText'],
  ['about.privacy.rights', 'about.privacy.rightsText'],
  ['about.privacy.ifNot', 'about.privacy.ifNotText'],
  ['about.privacy.cookies', 'about.privacy.cookiesText'],
  ['about.privacy.changes', 'about.privacy.changesText'],
] as const
const TERMS = ['about.terms.t1', 'about.terms.t2', 'about.terms.t3', 'about.terms.t4', 'about.terms.t5', 'about.terms.t6', 'about.terms.t7'] as const

onMounted(async () => {
  data.value = await loadAttribution()
  failed.value = !data.value
  // 從地圖或申請表單點過來時帶著 #privacy 這類錨點：內容讀到之後才捲得到
  await nextTick()
  const id = window.location.hash.slice(1)
  if (id) document.getElementById(id)?.scrollIntoView()
})
</script>

<template>
  <div class="min-h-screen bg-base-100 text-base-content">
    <header class="border-b border-base-content/15 bg-base-100">
      <div class="mx-auto flex max-w-3xl flex-wrap items-center gap-x-4 gap-y-1 px-4 py-3">
        <h1 class="flex items-center gap-2 text-lg font-semibold"><AppLogo />{{ t('about.title') }}</h1>
        <nav class="flex flex-wrap gap-x-3 text-sm">
          <a v-for="s in SECTIONS" :key="s" :href="`#${s}`" class="text-primary hover:underline">{{ sectionTitle[s] }}</a>
        </nav>
        <a href="/" class="ml-auto text-sm text-primary hover:underline" data-testid="about-back">{{ t('about.backToMap') }}</a>
      </div>
    </header>

    <main class="mx-auto max-w-3xl space-y-10 px-4 py-6 text-sm leading-relaxed">
      <section id="sources" class="space-y-3" data-testid="about-sources">
        <h2 class="text-base font-semibold">{{ t('about.nav.sources') }}</h2>
        <p>{{ t('about.sources.intro') }}</p>
        <p v-if="!data && !failed" class="text-base-content/70">{{ t('about.loading') }}</p>
        <p v-if="failed" class="text-error" role="alert">{{ t('about.loadFailed') }}</p>
        <template v-if="data">
          <p v-if="!data.sources.length" class="text-base-content/70">{{ t('about.sources.none') }}</p>
          <article v-for="s in ogdl" :key="s.code" class="rounded border border-base-content/15 p-3" :data-testid="`about-source-${s.code}`">
            <p v-for="(line, i) in ogdlNotice(s, english)" :key="i" :class="i === 0 ? 'font-medium' : ''">{{ line }}</p>
            <p v-if="s.url" class="mt-1"><a :href="s.url" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.sources.dataset') }}</a></p>
          </article>
          <article v-if="odbl.length" class="rounded border border-base-content/15 p-3" data-testid="about-source-osm">
            <p class="font-medium">{{ OSM_MARK }}</p>
            <p>{{ t('about.sources.odbl') }}</p>
            <ul class="list-disc pl-5 text-base-content/80">
              <li v-for="s in odbl" :key="s.code">{{ english ? s.titleEn ?? s.title : s.title }}{{ s.version ? t('common.paren', { text: s.version }) : '' }}</li>
            </ul>
            <p class="mt-1"><a :href="OSM_COPYRIGHT_URL" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.sources.odblLink') }}</a></p>
          </article>
          <p class="text-base-content/80">{{ t('about.sources.ownData') }}</p>
        </template>
        <h3 class="pt-2 font-semibold">{{ t('about.sources.basemaps') }}</h3>
        <ul class="list-disc pl-5">
          <li v-for="b in BASEMAPS" :key="b.key">{{ b.attribution }}</li>
        </ul>
        <p class="text-base-content/80">{{ t('about.sources.basemapNote') }}</p>
        <p class="text-base-content/80">{{ t('about.sources.disclaimer') }}</p>
        <p class="text-base-content/60">{{ t('about.sources.ogdl') }}{{ t('common.sep') }}<a :href="OGDL_URL" target="_blank" rel="noopener" class="text-primary hover:underline">{{ OGDL_URL }}</a></p>
      </section>

      <section id="license" class="space-y-3" data-testid="about-license">
        <h2 class="text-base font-semibold">{{ t('about.nav.license') }}</h2>
        <p>{{ t('about.license.p1', { operator }) }}</p>
        <p>{{ t('about.license.p2') }}</p>
        <p>{{ t('about.license.p3') }}</p>
        <p>{{ t('about.license.p4', { contact }) }}</p>
        <ul class="list-disc pl-5">
          <li>
            <a v-if="data?.site.sourceUrl" :href="data.site.sourceUrl" target="_blank" rel="noopener" class="text-primary hover:underline"
               data-testid="about-source-url">{{ t('about.license.source') }}</a>
            <span v-else>{{ t('about.license.notPublished') }}</span>
          </li>
          <li><a :href="AGPL_URL" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.license.agplLink') }}</a></li>
          <li><a :href="THIRD_PARTY_URL" target="_blank" rel="noopener" class="text-primary hover:underline">{{ t('about.license.thirdParty') }}</a></li>
        </ul>
      </section>

      <section id="privacy" class="space-y-3" data-testid="about-privacy">
        <h2 class="text-base font-semibold">{{ t('about.nav.privacy') }}</h2>
        <p>{{ t('about.privacy.intro') }}</p>
        <dl class="space-y-2">
          <div>
            <dt class="font-medium">{{ t('about.privacy.collector') }}</dt>
            <dd data-testid="about-collector">{{ t('about.privacy.collectorText', { operator, contact }) }}</dd>
          </div>
          <div v-for="[k, v] in PRIVACY" :key="k">
            <dt class="font-medium">{{ t(k) }}</dt>
            <dd>{{ t(v) }}</dd>
          </div>
        </dl>
      </section>

      <section id="terms" class="space-y-3" data-testid="about-terms">
        <h2 class="text-base font-semibold">{{ t('about.nav.terms') }}</h2>
        <p>{{ t('about.terms.intro') }}</p>
        <ol class="list-decimal space-y-1 pl-5">
          <li v-for="k in TERMS" :key="k">{{ t(k) }}</li>
        </ol>
      </section>

      <p class="border-t border-base-content/15 pt-3 text-xs text-base-content/60">{{ t('about.updated', { date: UPDATED }) }}</p>
    </main>
  </div>
</template>
