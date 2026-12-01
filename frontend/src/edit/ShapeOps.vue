<script setup lang="ts">
// 形狀操作（22-4a 第三步；決策紀錄第 26 條 2026-10-29「a3 的做法」第 3 點）：修改從第 2 區樹裡那個形狀的筆開始，
// 這裡收其他工具，只列目前這個形狀用得到的——修改中的狀態與連動相鄰、
// 水系的換成面、拆開、反轉、截斷、接合。原本分散在 LandmarkPanel、BuildingPanel、WaterPanel，搬過來沒改規則。22-4b 再推廣到所有圖層。
// 2026-11-01 使用者要求：從「屬性」頁籤搬到「編輯操作」頁籤（App.vue）。建物 0080 起走通用編輯（全面整合 U5b），建物專用的拆開拿掉；
// 地標 0083 起也是（U6b）：區塊加在第 2 區的樹（「＋ 增加區塊」），這裡原本「新的區塊：還沒畫」那一塊拿掉；區塊開放合併面、併成多塊、拆開（使用者 2026-11-10）
// 交通 0085 起也是（開發期程第 9 項）；23-3 的單線勾選放在這裡（選到的是中心線時；水系也用）
import HelpNote from '@/shared/components/HelpNote.vue'
import { t } from '@/shared/i18n'
import { computed } from 'vue'
import { BUILDING, isLandmarkKind, isTransportKind, isWaterKind, SITE, TRANSPORT_AREA, type GenericForm, type GenericKind, type GenericProps } from '@/shared/edit/api'

const linkNeighbors = defineModel<boolean>('linkNeighbors', { default: true })
/** 通用編輯的表單（換成面的級別寫在這裡，0052；水系 0077 起走通用編輯）；建物、地標不用 */
const zoomForm = defineModel<GenericForm | null>('zoomForm', { default: null })
/** 選到的中心線的單線標記（23-3；存檔時跟形狀一起送）；不是中心線時是 null，不顯示 */
const single = defineModel<boolean | null>('single', { default: null })
const props = defineProps<{
  /** x:圖層:點線面＝通用編輯（新圖層、0077 起的水系、0080 起的建物、0083 起的地標；全面整合 U2～U6b） */
  kind: GenericKind
  isNew: boolean
  geomDirty: boolean
  editingShape: boolean
  linkedNames: string[]
  busy: boolean
  /** 共用這個形狀的其他圖徵 */
  sharedBy: string | null
  /** 共用的面（0088，路口面）：可以改頂點，不能做形狀操作（拆開、合併面、併成多塊、拿掉；使用者 2026-11-11） */
  shared: boolean
  /** 通用編輯的一筆（換成面的自動級別與面寬） */
  feat: GenericProps | null
  /** 選到的這條線、這個面（通用編輯）：編號與來源 */
  geom: { id: number; sourceCode: string | null; methodCode: string | null } | null
  splitting: boolean
  splitCount: number
  cutting: boolean
  lineTool: 'reverse' | 'cut' | 'join' | null
  lineToolReady: boolean
  /** 合併面（面）、併成多塊（面、線）：22-4b，0076 起依點線面 */
  areaMerge: boolean
  areaMode: 'merge' | 'collect'
  areaMergeReady: boolean
}>()
const emit = defineEmits<{
  'start-split': []
  'toggle-cut': []
  'confirm-split': []
  'cancel-split': []
  'line-tool': [tool: 'reverse' | 'cut' | 'join']
  'confirm-line-tool': []
  'cancel-line-tool': []
  'area-merge': [mode: 'merge' | 'collect']
  'confirm-area-merge': []
  'cancel-area-merge': []
}>()

const isWater = computed(() => isWaterKind(props.kind))
/** 建物（0080 起走通用編輯）：合併時坐落於另一棟的地標改坐落於這棟 */
const isBuilding = computed(() => props.kind === BUILDING)
const isGeneric = computed(() => props.kind.startsWith('x:'))
const isLandmark = computed(() => isLandmarkKind(props.kind))
/** 通用編輯的線、面（全面整合 U3：形狀操作依點線面）；點只有連動 */
const isLineShape = computed(() => isGeneric.value && props.kind.endsWith(':line'))
/** 每個形狀各自操作的：拆開、線的工具 */
const perShape = computed(() => isGeneric.value && !props.kind.endsWith(':point'))
const owner = computed(() => (isWater.value ? t('edit.shape.waterFeature') : isTransportKind(props.kind) ? t('edit.shape.road') : isBuilding.value ? t('edit.shape.building') : isLandmark.value ? t('edit.shape.landmark') : t('edit.shape.feature')))
const METHOD: Record<string, string> = { manual_digitize: t('edit.shape.manuallyDigitized'), osm: 'OpenStreetMap' }
const LINE_TOOLS = [
  { key: 'reverse', label: t('edit.reverseDirection'), hint: t('edit.shape.reverseVertexOrderSectionFlow') },
  { key: 'cut', label: t('edit.shape.cut'), hint: t('edit.shape.clickBreakPointLineLine') },
  { key: 'join', label: t('edit.shape.join'), hint: t('edit.shape.joinAnotherLineWhoseEndpoint') },
] as const
// 換成面的級別（0052）：資料庫只收 z10～z22；比例尺以緯度 24°、96 dpi 估（143,010 m ÷ 2^z 每像素）
const ZOOMS = Array.from({ length: 13 }, (_, i) => i + 10)
const scaleOf = (z: number) => {
  const s = 143010 / 2 ** z / 0.000264583
  return s >= 10000 ? t('edit.shape.n10000', { s: (s / 10000).toFixed(s >= 100000 ? 0 : 1) }) : `${Math.round(s / 100) * 100}`
}
const autoLabel = computed(() => {
  const w = props.feat
  if (!w || w.shapeZoomAuto == null) return ''
  return t('common.paren', { text: `z${w.shapeZoomAuto}${w.shapeWidthM != null ? t('edit.shape.aboutMFaceWidth', { shapeWidthM: w.shapeWidthM }) : ''}` })
})
const hasZoom = computed(() => !!zoomForm.value && !!props.feat && (props.feat.shapeZoomAuto != null || props.feat.shapeZoom != null)
  && 'shapeZoom' in zoomForm.value)
const shapeState = computed(() => (props.editingShape ? t('edit.shape.editingDragVerticesTakesEffect') : props.geomDirty ? t('edit.shape.shapeChangedTakesEffectWhen') : ''))
const show = computed(() => shapeState.value || props.sharedBy || (!props.isNew && isGeneric.value))
const areaNoun = computed(() => (isBuilding.value ? t('edit.building2') : isWater.value ? t('edit.waterFace') : props.kind === TRANSPORT_AREA ? t('edit.roadFace')
  : props.kind === SITE ? t('edit.landmarkBlock') : t('edit.faceFeature')))
</script>

<template>
  <section v-if="show" class="flex flex-col gap-2 rounded border border-base-content/20 px-2 py-1.5 text-sm" :aria-label="t('edit.shape.shapeOperations')" data-testid="shape-ops">
    <!-- 說明文字收進標題後面的說明鈕（使用者 2026-11-24） -->
    <h3 class="flex items-center gap-0.5 font-semibold">{{ t('edit.shape.shapeOperations') }}
      <HelpNote :title="t('edit.shape.shapeOperations')" testid="ops-shape"><p>{{ t('edit.shape.changeShapeStartPencilShape') }}</p></HelpNote></h3>
    <p v-if="shapeState" class="text-xs" data-testid="ops-state">{{ shapeState }}</p>

    <p v-if="sharedBy || shared" class="rounded border border-warning/60 px-2 py-1 text-xs" data-testid="ops-shared">
      {{ t('edit.shape.shapeAlsoBelongsTheyChange', { sharedBy: sharedBy ?? t('edit.shape.otherFeatures') }) }}<template v-if="shared">
        {{ t('edit.shape.verticesCanEditedSharedEndpoints') }}</template>
    </p>

    <!-- 通用編輯（建物、水系、新圖層）：共端點的相鄰圖徵一起移動（使用者決定，預設開；那一層的吸附也要開著。
         同一個圖層的線、面之間，加上後台「圖層」分頁設定成連動的圖層，0079） -->
    <template v-if="!isNew && isGeneric">
      <!-- 相鄰同步（使用者 2026-11-24 改名，同臨時圖層）：說明在後面的說明鈕 -->
      <div class="flex items-center gap-1">
        <label class="flex items-center gap-1">
          <input v-model="linkNeighbors" type="checkbox" class="checkbox checkbox-xs" data-testid="ops-link-neighbors" />{{ t('edit.temp.share') }}
        </label>
        <HelpNote :title="t('edit.temp.share')" testid="ops-link">
          <p>{{ t('edit.shape.syncNeighborsNote', { isBuilding: isBuilding ? t('edit.shape.buildings') : t('edit.shape.features'), isLandmark: isLandmark ? t('edit.shape.pointsDoNotTakePart') : '' }) }}</p>
        </HelpNote>
      </div>
      <p v-if="linkedNames.length" class="rounded border border-warning/60 px-2 py-1 text-xs" data-testid="ops-linked">
        {{ t('edit.shape.willAlsoChangeTheySaved', { linkedNames: linkedNames.join(t('common.listSep')) }) }}
      </p>
    </template>

    <!-- 跨兩筆（22-4b）：合併面（0068，面 dissolve 成一個）、併成多塊（0076 起搬過來成為另一個形狀）；先選的這一筆保留 -->
    <template v-if="!isNew && perShape && !shared">
      <div v-if="areaMerge" class="flex flex-col gap-1 rounded border border-warning/60 px-2 py-1" data-testid="ops-area-merge">
        <p v-if="areaMode === 'merge'">{{ t('edit.shape.clickOtherMergeMustTouch', { areaNoun, isBuilding: isBuilding ? t('edit.shape.landmarksLocatedLocatedBuildingInstead') : '' }) }}</p>
        <!-- 併成多塊（0076，依角色數量規則；水系 0077、建物 0079 起不限個數）：搬過來成為另一個形狀 -->
        <p v-else>{{ t('edit.shape.clickOtherFeatureMergeMoves', { isLineShape: isLineShape ? t('edit.shape.lineEndpointsNotTouchingUse') : t('edit.shape.faceSeparateNotTouchingUse'), isLineShape2: isLineShape ? t('edit.line') : t('edit.shape.face'), isBuilding: isBuilding ? t('edit.shape.landmarksLocatedLocatedBuildingInstead') : '' }) }}</p>
        <div class="flex flex-wrap items-center gap-2">
          <button type="button" class="btn-solid rounded px-2 py-0.5" :disabled="busy || !areaMergeReady" data-testid="ops-area-merge-confirm"
                  @click="emit('confirm-area-merge')">{{ t('edit.shape.confirm', { merge: areaMode === 'merge' ? t('edit.shape.mergeFaces3') : t('edit.shape.combineIntoParts3') }) }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" @click="emit('cancel-area-merge')">{{ t('common.cancel') }}</button>
        </div>
      </div>
      <div v-else-if="!splitting && !lineTool" class="flex flex-wrap items-center gap-2">
        <button v-if="!isLineShape" type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="geomDirty"
                :title="t('edit.shape.mergeAnotherTouchingFeatureInto')" data-testid="ops-area-merge-start" @click="emit('area-merge', 'merge')">{{ t('edit.shape.mergeFaces') }}</button>
        <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="geomDirty"
                :title="t('edit.shape.takeAnotherNonTouchingFeature')" data-testid="ops-area-collect-start" @click="emit('area-merge', 'collect')">{{ t('edit.shape.combineIntoParts') }}</button>
      </div>
    </template>

    <!-- 通用編輯（建物、水系、新圖層）：選到的這條線、這個面的來源；換成面（0052）；拆開；線的工具（23-3） -->
    <template v-if="perShape && !isNew && geom">
      <p class="text-xs text-base-content/70" data-testid="ops-geom">
        {{ t('edit.shape.selectedSource', { isLineShape: isLineShape ? t('edit.class.line') : t('edit.class.face'), id: geom.id, sourceCode: geom.sourceCode ?? '—' }) }}<template v-if="geom.methodCode">{{ t('common.paren', { text: (METHOD[geom.methodCode] ?? geom.methodCode) }) }}</template>
      </p>
      <!-- 單線（23-3）：中心線標成單線就以線畫在地圖上（沒有面的路段、細小水路）；存檔後生效 -->
      <label v-if="single !== null" class="flex items-center gap-1" :title="t('edit.shape.centerlineMarkedSingleLineDrawn')">
        <input v-model="single" type="checkbox" class="checkbox checkbox-xs" data-testid="ops-single" />
        {{ t('edit.shape.singleLineDrawnLineMap') }}
      </label>
      <div v-if="hasZoom && zoomForm" class="flex items-center gap-2">
        <label class="shrink-0" for="ops-shape-zoom" :title="t('edit.shape.belowLevelCenterlineDrawnLevel')">{{ t('edit.shape.switchFace') }}</label>
        <select id="ops-shape-zoom" v-model="zoomForm.shapeZoom" class="min-w-0 flex-1" data-testid="ops-shape-zoom">
          <option :value="null">{{ t('edit.shape.auto', { autoLabel }) }}</option>
          <option v-for="z in ZOOMS" :key="z" :value="z">{{ t('edit.shape.zAbout1', { z, z2: scaleOf(z) }) }}</option>
        </select>
      </div>

      <!-- 拆開（使用者選「選要拆出去的段或塊，其餘不動」） -->
      <div v-if="splitting" class="flex flex-col gap-1 rounded border border-warning/60 px-2 py-1" data-testid="ops-split">
        <p>{{ t('edit.shape.clickLineSectionsFaceParts', { owner }) }}</p>
        <p class="text-xs text-base-content/70">{{ t('edit.shape.whatSplitOffBecomesNew') }}</p>
        <div class="flex flex-wrap items-center gap-2">
          <span data-testid="ops-split-count">{{ t('edit.shape.sectionsPartsSelected', { splitCount }) }}</span>
          <button type="button" class="rounded border px-2 py-0.5" :class="cutting ? 'btn-solid border-transparent' : 'border-base-content/30 bg-base-100'"
                  :aria-pressed="cutting" data-testid="ops-cut" @click="emit('toggle-cut')">{{ t('edit.shape.cutVertex') }}</button>
          <button type="button" class="btn-solid rounded px-2 py-0.5" :disabled="busy || !splitCount" data-testid="ops-split-confirm" @click="emit('confirm-split')">{{ t('edit.shape.confirmSplit') }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" @click="emit('cancel-split')">{{ t('edit.shape.cancelSplit') }}</button>
        </div>
      </div>
      <div v-else-if="!shared" class="flex flex-wrap items-center gap-2">
        <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" :disabled="geomDirty" data-testid="ops-split-start" @click="emit('start-split')">{{ t('edit.shape.split') }}</button>
        <template v-if="isLineShape">
          <button v-for="t in LINE_TOOLS" :key="t.key" type="button" class="rounded border px-2 py-0.5"
                  :class="lineTool === t.key ? 'btn-solid border-transparent' : 'border-base-content/30 bg-base-100'"
                  :aria-pressed="lineTool === t.key" :disabled="t.key !== 'reverse' && geomDirty" :title="t.hint"
                  :data-testid="`ops-line-${t.key}`" @click="emit('line-tool', t.key)">{{ t.label }}</button>
        </template>
      </div>
      <div v-if="lineTool === 'cut' || lineTool === 'join'" class="flex flex-col gap-1 rounded border border-warning/60 px-2 py-1" data-testid="ops-line-tool">
        <p v-if="lineTool === 'cut'">{{ t('edit.shape.clickPointLineBreakSections') }}</p>
        <p v-else>{{ t('edit.shape.clickOtherLineConnectEndpoints') }}</p>
        <div class="flex flex-wrap items-center gap-2">
          <button type="button" class="btn-solid rounded px-2 py-0.5" :disabled="busy || !lineToolReady" data-testid="ops-line-tool-confirm"
                  @click="emit('confirm-line-tool')">{{ t('edit.shape.confirm2', { cut: lineTool === 'cut' ? t('edit.shape.cut2') : t('edit.shape.join2') }) }}</button>
          <button type="button" class="rounded border border-base-content/30 bg-base-100 px-2 py-0.5" @click="emit('cancel-line-tool')">{{ t('common.cancel') }}</button>
        </div>
      </div>
    </template>
  </section>
</template>
