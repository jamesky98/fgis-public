import { describe, expect, it } from 'vitest'
import { fetchMembers, membersSummary, type Members } from './members'

const M: Members = {
  id: 7, name: '台灣大道', typeCode: 'TRN.ROAD', typeName: '道路', noGeom: true,
  members: [{ id: 11, name: '台灣大道一段', typeName: '道路' }, { id: 12, name: '台灣大道二段', typeName: '道路' }],
  towns: ['中區', '西區'],
}

describe('fetchMembers（0070）', () => {
  it('取成員；地圖上看不到的（404）回 null；其他錯誤丟出', async () => {
    const seen: string[] = []
    const fake = (status: number, body: unknown) =>
      (async (url: string) => (seen.push(url), new Response(JSON.stringify(body), { status }))) as unknown as typeof fetch
    expect((await fetchMembers(7, { fetch: fake(200, M) }))?.members.length).toBe(2)
    expect(seen).toEqual(['/api/features/7/members'])
    expect(await fetchMembers(7, { fetch: fake(404, {}) })).toBeNull()
    await expect(fetchMembers(7, { fetch: fake(500, {}) })).rejects.toThrow('500')
  })
})

describe('membersSummary', () => {
  it('沒有幾何的說明、經過的區、成員筆數', () => {
    expect(membersSummary(M)).toEqual(['沒有自己的形狀，地圖上畫的是它的成員', '經過：中區、西區', '成員 2 筆'])
  })
  it('有自己形狀的不說「沒有自己的形狀」；沒有經過的區不列；沒有成員的說明', () => {
    expect(membersSummary({ ...M, noGeom: false, towns: [], members: [] })).toEqual(['目前沒有地圖上看得到的成員'])
  })
})
