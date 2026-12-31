<script setup lang="ts">
// 「關於」頁（0128；決策紀錄第 47 條決定一、決定二第 2、4 點；開發期程第 21 項）：
// 布局（使用者 2026-12-02 在白板定案）：首頁是放大的主視覺（Logo、名稱、口號）＋切換列＋特色卡片；
// 點切換列的項目，主視覺縮成橫條、下方只放那一項。操作說明是左目錄、右內容；其他項目單欄。
// 右上角固定有「回到地圖」。色系：白灰底、淺藍（都市簡約）。
// 資料來源只列地圖上用到的（依資料算；政府資料附完整的顯名聲明）、程式授權（AGPL-3.0-only＋附加條件）、隱私權政策、服務條款。
// 營運者、聯絡信箱、原始碼網址來自部署的環境變數（/api/attribution 的 site），沒設定時寫「尚未設定」
import AppLogo from '@/shared/components/AppLogo.vue'
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { englishNames, t } from '@/shared/i18n'
import { loadAttribution, OSM_COPYRIGHT_URL, type Attribution } from '@/shared/map/attribution'
import { BASEMAPS } from '@/shared/map/basemap'
import { ogdlNotice, OGDL_URL } from './notice'
// 首頁的實機畫面（2026-12-02 在開發機連 NAS 測試資料拍，臺中市區、明亮主題、未登入，沒有個資）
import shotBrowse from './shots/browse.webp'
import shotDetail from './shots/detail.webp'
import shotSearch from './shots/search.webp'
// 編輯頁兩張（2026-12-02 使用者登入測試站後拍，只點選、沒有存檔）：屬性面板、關係（Group、歷史）
import shotEditAttrs from './shots/edit-attrs.webp'
import shotEditRelations from './shots/edit-relations.webp'
// 參考影像的控制點對位（2026-12-02 使用者在測試站載入影像、定位後拍；影像只在瀏覽器處理）
import shotGeoref from './shots/georef.webp'
import shotTempLayer from './shots/temp-layer.webp'
import shotVectorEdit from './shots/vector-edit.webp'
import { backHref, HELP_CHAPTERS, parseHash, TABS, type HelpChapter, type Tab } from './route'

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

const tabTitle: Record<Tab, string> = {
  intro: t('about.nav.intro'), help: t('about.nav.help'), sources: t('about.nav.sources'),
  license: t('about.nav.license'), legal: t('about.nav.legal'),
}
const CARDS = [
  ['about.home.c1t', 'about.home.c1'],
  ['about.home.c2t', 'about.home.c2'],
  ['about.home.c3t', 'about.home.c3'],
] as const
/** 首頁的功能特色：標題、簡單敘述、實機畫面（左右交錯） */
const FEATURE_ROWS = [
  { src: shotBrowse, title: 'about.home.fBrowseT', text: 'about.home.fBrowse' },
  { src: shotDetail, title: 'about.home.fScaleT', text: 'about.home.fScale' },
  { src: shotSearch, title: 'about.home.fSearchT', text: 'about.home.fSearch' },
  { src: shotEditAttrs, title: 'about.home.fEditT', text: 'about.home.fEdit' },
  { src: shotEditRelations, title: 'about.home.fRelationT', text: 'about.home.fRelation' },
  { src: shotTempLayer, title: 'about.home.fTempT', text: 'about.home.fTemp' },
  { src: shotGeoref, title: 'about.home.fGeorefT', text: 'about.home.fGeoref' },
  { src: shotVectorEdit, title: 'about.home.fVectorT', text: 'about.home.fVector' },
] as const
const PURPOSE = ['about.intro.purpose1', 'about.intro.purpose2', 'about.intro.purpose3'] as const
const FEATURES = ['about.intro.f1', 'about.intro.f2', 'about.intro.f3', 'about.intro.f4', 'about.intro.f5', 'about.intro.storage'] as const
const HELP: Record<HelpChapter, { title: string, paras: readonly string[] }> = {
  start: { title: 'about.help.start', paras: ['about.help.start1', 'about.help.start2', 'about.help.start3'] },
  browse: { title: 'about.help.browse', paras: ['about.help.browse1', 'about.help.browse2', 'about.help.browse3'] },
  edit: { title: 'about.help.edit', paras: ['about.help.edit1', 'about.help.edit2', 'about.help.edit3'] },
  admin: { title: 'about.help.admin', paras: ['about.help.admin1', 'about.help.admin2', 'about.help.admin3'] },
  faq: { title: 'about.help.faq', paras: ['about.help.faq1', 'about.help.faq2', 'about.help.faq3'] },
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

const back = backHref(document.referrer, window.location.origin)
const tab = ref<Tab | null>(null)

/** 依網址的錨點切項目；錨點是某一節時捲過去，否則回到最上面 */
async function applyHash() {
  const r = parseHash(window.location.hash)
  tab.value = r.tab
  await nextTick()
  if (r.anchor) document.getElementById(r.anchor)?.scrollIntoView()
  else window.scrollTo(0, 0)
}
function goHome() {
  history.pushState(null, '', window.location.pathname + window.location.search)
  void applyHash()
}

onMounted(async () => {
  window.addEventListener('hashchange', applyHash)
  await applyHash()
  data.value = await loadAttribution()
  failed.value = !data.value
  // 從地圖或申請表單點過來時帶著 #privacy 這類錨點：資料來源讀到之後版面會變高，再捲一次
  const r = parseHash(window.location.hash)
  if (r.anchor) { await nextTick(); document.getElementById(r.anchor)?.scrollIntoView() }
})
onBeforeUnmount(() => window.removeEventListener('hashchange', applyHash))
</script>

<template>
  <div class="about min-h-screen text-sm" :class="{ sub: tab }">
    <header class="hero" data-testid="about-hero">
      <svg class="sky" viewBox="0 0 800 110" preserveAspectRatio="none" aria-hidden="true">
        <path d="M0 110V70h40V40h30v30h20V20h36v50h24V55h30v15h40V30h28v40h22V50h34v20h30V10h40v60h26V45h30v25h36V35h24v35h30V60h40v-25h30v35h36V50h28v20h40v40z" />
      </svg>
      <a href="./" class="hero-brand" :title="t('about.home.link')" data-testid="about-home" @click.prevent="goHome">
        <span class="hero-logo"><AppLogo /></span>
        <span class="hero-name">{{ t('about.siteName') }}</span>
      </a>
      <p class="hero-slogan">f is for Feature, Future, and Fun</p>
      <a :href="back" class="back" data-testid="about-back">← {{ t('about.backToMap') }}</a>
    </header>

    <nav class="tabs" :aria-label="t('about.pageName')">
      <a v-if="tab" href="./" class="home-tab" data-testid="about-tab-home" @click.prevent="goHome">{{ t('about.home.tab') }}</a>
      <a v-for="k in TABS" :key="k" :href="`#${k}`" :class="{ on: tab === k }" :aria-current="tab === k ? 'page' : undefined"
         :data-testid="`about-tab-${k}`">{{ tabTitle[k] }}</a>
    </nav>

    <!-- 首頁 -->
    <main v-if="!tab" class="page" data-testid="about-home-page">
      <h1 class="lead-title">{{ t('about.tagline') }}</h1>
      <p class="muted">{{ t('about.home.lead') }}</p>
      <div class="cards">
        <div v-for="[h, p] in CARDS" :key="h" class="card">
          <b>{{ t(h) }}</b>
          <p>{{ t(p) }}</p>
        </div>
      </div>
      <h2 class="pt-10">{{ t('about.home.features') }}</h2>
      <div class="features" data-testid="about-features">
        <section v-for="f in FEATURE_ROWS" :key="f.title" class="feature">
          <div class="feature-text">
            <h3>{{ t(f.title) }}</h3>
            <p>{{ t(f.text) }}</p>
          </div>
          <a :href="f.src" target="_blank" rel="noopener" class="feature-shot">
            <img :src="f.src" :alt="t(f.title)" loading="lazy" width="800" height="500" />
          </a>
        </section>
      </div>
      <p class="muted pt-4">{{ t('about.home.more') }}</p>
      <p class="name-note" data-testid="about-name-note">{{ t('about.nameNote') }}</p>
    </main>

    <!-- 專案介紹 -->
    <main v-else-if="tab === 'intro'" class="page space-y-3" data-testid="about-intro">
      <h2>{{ t('about.nav.intro') }}</h2>
      <p>{{ t('about.home.lead') }}</p>
      <p class="name-note">{{ t('about.nameNote') }}</p>
      <h3>{{ t('about.intro.purposeH') }}</h3>
      <p>{{ t('about.intro.purpose') }}</p>
      <ol class="list-decimal space-y-1 pl-5">
        <li v-for="k in PURPOSE" :key="k">{{ t(k) }}</li>
      </ol>
      <h3>{{ t('about.intro.featuresH') }}</h3>
      <ul class="list-disc space-y-1 pl-5">
        <li v-for="k in FEATURES" :key="k">{{ t(k) }}</li>
      </ul>
      <h3>{{ t('about.intro.archH') }}</h3>
      <p>{{ t('about.intro.arch') }}</p>
    </main>

    <!-- 操作說明：左目錄、右內容 -->
    <main v-else-if="tab === 'help'" class="page help" data-testid="about-help">
      <nav class="toc" :aria-label="t('about.nav.help')">
        <a v-for="c in HELP_CHAPTERS" :key="c" :href="`#help-${c}`">{{ t(HELP[c].title) }}</a>
      </nav>
      <div class="min-w-0">
        <h2>{{ t('about.nav.help') }}</h2>
        <p class="muted pb-2">{{ t('about.help.lead') }}</p>
        <section v-for="c in HELP_CHAPTERS" :id="`help-${c}`" :key="c" class="chapter space-y-2">
          <h3>{{ t(HELP[c].title) }}</h3>
          <p v-for="k in HELP[c].paras" :key="k">{{ t(k) }}</p>
        </section>
      </div>
    </main>

    <!-- 資料來源 -->
    <main v-else-if="tab === 'sources'" class="page space-y-3" data-testid="about-sources">
      <h2>{{ t('about.nav.sources') }}</h2>
      <p>{{ t('about.sources.intro') }}</p>
      <p v-if="!data && !failed" class="muted">{{ t('about.loading') }}</p>
      <p v-if="failed" class="text-error" role="alert">{{ t('about.loadFailed') }}</p>
      <template v-if="data">
        <p v-if="!data.sources.length" class="muted">{{ t('about.sources.none') }}</p>
        <article v-for="s in ogdl" :key="s.code" class="box" :data-testid="`about-source-${s.code}`">
          <p v-for="(line, i) in ogdlNotice(s, english)" :key="i" :class="i === 0 ? 'font-medium' : ''">{{ line }}</p>
          <p v-if="s.url" class="mt-1"><a :href="s.url" target="_blank" rel="noopener" class="link">{{ t('about.sources.dataset') }}</a></p>
        </article>
        <article v-if="odbl.length" class="box" data-testid="about-source-osm">
          <p class="font-medium">{{ OSM_MARK }}</p>
          <p>{{ t('about.sources.odbl') }}</p>
          <ul class="list-disc pl-5">
            <li v-for="s in odbl" :key="s.code">{{ english ? s.titleEn ?? s.title : s.title }}{{ s.version ? t('common.paren', { text: s.version }) : '' }}</li>
          </ul>
          <p class="mt-1"><a :href="OSM_COPYRIGHT_URL" target="_blank" rel="noopener" class="link">{{ t('about.sources.odblLink') }}</a></p>
        </article>
        <p>{{ t('about.sources.ownData') }}</p>
      </template>
      <h3>{{ t('about.sources.basemaps') }}</h3>
      <ul class="list-disc pl-5">
        <li v-for="b in BASEMAPS" :key="b.key">{{ b.attribution }}</li>
      </ul>
      <p>{{ t('about.sources.basemapNote') }}</p>
      <p>{{ t('about.sources.disclaimer') }}</p>
      <p class="muted">{{ t('about.sources.ogdl') }}{{ t('common.sep') }}<a :href="OGDL_URL" target="_blank" rel="noopener" class="link">{{ OGDL_URL }}</a></p>
    </main>

    <!-- 程式授權 -->
    <main v-else-if="tab === 'license'" class="page space-y-3" data-testid="about-license">
      <h2>{{ t('about.nav.license') }}</h2>
      <p>{{ t('about.license.p1', { operator }) }}</p>
      <p>{{ t('about.license.p2') }}</p>
      <p>{{ t('about.license.p3') }}</p>
      <p>{{ t('about.license.p4', { contact }) }}</p>
      <ul class="list-disc pl-5">
        <li>
          <a v-if="data?.site.sourceUrl" :href="data.site.sourceUrl" target="_blank" rel="noopener" class="link"
             data-testid="about-source-url">{{ t('about.license.source') }}</a>
          <span v-else>{{ t('about.license.notPublished') }}</span>
        </li>
        <li><a :href="AGPL_URL" target="_blank" rel="noopener" class="link">{{ t('about.license.agplLink') }}</a></li>
        <li><a :href="THIRD_PARTY_URL" target="_blank" rel="noopener" class="link">{{ t('about.license.thirdParty') }}</a></li>
      </ul>
    </main>

    <!-- 隱私權政策及服務條款 -->
    <main v-else class="page space-y-8" data-testid="about-legal">
      <section id="privacy" class="space-y-3" data-testid="about-privacy">
        <h2>{{ t('about.nav.privacy') }}</h2>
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
        <h2>{{ t('about.nav.terms') }}</h2>
        <p>{{ t('about.terms.intro') }}</p>
        <ol class="list-decimal space-y-1 pl-5">
          <li v-for="k in TERMS" :key="k">{{ t(k) }}</li>
        </ol>
      </section>
      <p class="updated">{{ t('about.updated', { date: UPDATED }) }}</p>
    </main>
  </div>
</template>

<style scoped>
/* 都市簡約：白灰底、淺藍、細線、少陰影（關於頁固定明亮主題，about/index.html） */
.about {
  --a-bg: #f3f5f7;
  --a-sky: #e6f0fa;
  --a-skyline: #d6e6f5;
  --a-line: #d5dde6;
  --a-accent: #2f6fa8;
  --a-strong: #1f4f7a;
  --a-text: #2b3440;
  --a-muted: #4f5d6b;
  background: var(--a-bg);
  color: var(--a-text);
  line-height: 1.8;
}
.hero {
  position: relative;
  height: 300px;
  overflow: hidden;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 0.6rem;
  background: linear-gradient(180deg, var(--a-sky), var(--a-bg));
  border-bottom: 1px solid var(--a-line);
  transition: height 0.45s ease;
}
.sky { position: absolute; inset: auto 0 0 0; width: 100%; height: 110px; fill: var(--a-skyline); transition: opacity 0.3s; }
.hero-brand { position: relative; display: flex; flex-direction: column; align-items: center; gap: 0.9rem; color: var(--a-text); text-decoration: none; transition: gap 0.45s; }
.hero-logo { display: inline-flex; transform: scale(2.6); transform-origin: center; margin: 1.4rem 0 0.6rem; transition: transform 0.45s, margin 0.45s; }
/* Logo 在關於頁用淺藍色系的重點藍（主題的 primary 是紫色） */
.hero-logo :deep([data-testid='app-logo']) { background: #4a8bc4; color: #fff; }
.hero-name { font-size: 1.75rem; font-weight: 300; letter-spacing: 0.1em; transition: font-size 0.45s; }
.hero-slogan { position: relative; color: #5d7590; letter-spacing: 0.05em; transition: opacity 0.3s; }
.back {
  position: absolute; top: 0.9rem; right: 1rem; z-index: 1;
  border: 1px solid #9dbfdf; border-radius: 999px; background: #fff;
  padding: 0.2rem 0.9rem; font-size: 0.8rem; color: var(--a-strong); text-decoration: none;
}
.back:hover { background: var(--a-accent); border-color: var(--a-accent); color: #fff; }
.sub .hero { height: 64px; flex-direction: row; justify-content: flex-start; padding: 0 1.25rem; }
.sub .hero-brand { flex-direction: row; gap: 0.6rem; }
.sub .hero-logo { transform: scale(1.15); margin: 0; }
.sub .hero-name { font-size: 1.05rem; }
.sub .hero-slogan, .sub .sky { opacity: 0; position: absolute; pointer-events: none; }
.tabs {
  position: sticky; top: 0; z-index: 10;
  display: flex; justify-content: center; gap: 0.25rem; overflow-x: auto;
  background: #fff; border-bottom: 1px solid var(--a-line); padding: 0 0.75rem;
}
.tabs a {
  flex: none; padding: 0.7rem 0.9rem; color: var(--a-muted); text-decoration: none;
  border-bottom: 2px solid transparent; white-space: nowrap;
}
.tabs a:hover { color: var(--a-accent); }
.tabs a.home-tab { color: var(--a-accent); border-right: 1px solid var(--a-line); border-bottom-color: transparent; margin-right: 0.25rem; }
.tabs a.on { color: var(--a-strong); border-bottom-color: #4a8bc4; font-weight: 600; }
@media (max-width: 640px) { .tabs { justify-content: flex-start; } }
.page { max-width: 52rem; margin: 0 auto; padding: 1.5rem 1.25rem 3rem; }
.page h2 { font-size: 1.15rem; font-weight: 500; color: var(--a-strong); }
.page h3 { padding-top: 0.5rem; font-weight: 600; color: var(--a-strong); }
.lead-title { font-size: 1.25rem; font-weight: 400; color: var(--a-strong); margin-bottom: 0.4rem; }
.muted { color: var(--a-muted); }
.link { color: var(--a-accent); }
.link:hover { text-decoration: underline; }
.cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(14rem, 1fr)); gap: 0.9rem; margin-top: 1.2rem; }
.card, .box { background: #fff; border: 1px solid var(--a-line); border-radius: 6px; padding: 1rem; }
.card b { display: block; color: var(--a-strong); margin-bottom: 0.3rem; }
.card p { color: var(--a-muted); }
.features { display: flex; flex-direction: column; gap: 2rem; margin-top: 1rem; }
.feature { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 3fr); gap: 1.5rem; align-items: center; }
.feature:nth-child(even) .feature-text { order: 2; }
.feature-text h3 { padding-top: 0; font-size: 1.05rem; font-weight: 500; color: var(--a-strong); border-left: 3px solid #4a8bc4; padding-left: 0.6rem; margin-bottom: 0.4rem; }
.feature-text p { color: var(--a-muted); }
.feature-shot { display: block; background: #fff; border: 1px solid var(--a-line); border-radius: 6px; overflow: hidden; }
.feature-shot img { display: block; width: 100%; height: auto; }
@media (max-width: 640px) {
  .feature { grid-template-columns: minmax(0, 1fr); }
  .feature:nth-child(even) .feature-text { order: 0; }
}
.help { max-width: 64rem; display: grid; grid-template-columns: 11rem minmax(0, 1fr); gap: 1.75rem; }
.toc {
  position: sticky; top: 3.5rem; align-self: start;
  display: flex; flex-direction: column; background: #fff; border: 1px solid var(--a-line); border-radius: 6px; padding: 0.4rem 0;
}
.toc a { padding: 0.35rem 1rem; color: var(--a-muted); text-decoration: none; }
.toc a:hover { background: #eef4fa; color: var(--a-strong); }
.chapter { scroll-margin-top: 3.5rem; padding-bottom: 1.25rem; }
#privacy, #terms { scroll-margin-top: 3.5rem; }
@media (max-width: 720px) {
  .help { grid-template-columns: minmax(0, 1fr); }
  .toc { position: static; flex-direction: row; flex-wrap: wrap; }
}
.name-note { margin-top: 1rem; border-left: 3px solid var(--a-line); padding-left: 0.6rem; font-size: 0.8rem; color: var(--a-muted); }
.updated { border-top: 1px solid var(--a-line); padding-top: 0.75rem; font-size: 0.75rem; color: var(--a-muted); }
</style>
