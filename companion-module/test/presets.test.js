import { test } from 'node:test'
import assert from 'node:assert/strict'
import { presetDefinitions } from '../src/presets.js'
import { actionDefinitions } from '../src/actions.js'
import { feedbackDefinitions } from '../src/feedbacks.js'

const state = { inputs: [{ number: 1, name: 'Cam 1' }, { number: 2, name: 'Cam 2' }] }

test('ME 2 preset page: 32 buttons, every action and feedback exists', () => {
	const { structure, presets } = presetDefinitions(state)
	const page = structure.find((s) => s.id === 'me2')
	assert.ok(page)
	const ids = page.definitions.flatMap((d) => d.presets)
	assert.equal(ids.length, 32)
	assert.equal(new Set(ids).size, 32)
	const actions = actionDefinitions(state, async () => {}, null, () => {})
	const feedbacks = feedbackDefinitions({ state })
	for (const id of ids) {
		const p = presets[id]
		assert.ok(p, id)
		for (const a of p.steps[0].down) assert.ok(actions[a.actionId], `${id}: action ${a.actionId}`)
		for (const f of p.feedbacks) assert.ok(feedbacks[f.feedbackId], `${id}: feedback ${f.feedbackId}`)
	}
})

test('ME 2 actions send Mix=1 or their own function', async () => {
	const sent = []
	const a = actionDefinitions(state, async (fn, p) => sent.push([fn, p]), null, () => {})
	await a.me2_preview_input.callback({ options: { input: '2' } })
	await a.me2_cut.callback({ options: {} })
	await a.me2_auto.callback({ options: {} })
	await a.me2_overlay.callback({ options: { channel: '3', input: '' } })
	await a.master_ftb.callback({ options: {} })
	await a.me2_onoff.callback({ options: { mode: 'ME2Off' } })
	assert.deepEqual(sent, [
		['PreviewInput', { input: '2', Mix: 1 }],
		['Cut', { Mix: 1 }],
		['Fade', { Mix: 1 }],
		['OverlayInput3Last', { Mix: 1 }],
		['MasterFadeToBlack', {}],
		['ME2Off', undefined],
	])
})

test('Data preset page: every action and feedback exists, row actions send the source name', async () => {
	const { structure, presets } = presetDefinitions(state)
	const page = structure.find((s) => s.id === 'data')
	assert.ok(page)
	const ids = page.definitions.flatMap((d) => d.presets)
	assert.equal(ids.length, 4)
	const sent = []
	const actions = actionDefinitions(state, async (fn, p) => sent.push([fn, p]), async (fn, p) => sent.push([fn, p]), () => {})
	const feedbacks = feedbackDefinitions({ state })
	for (const id of ids) {
		const p = presets[id]
		assert.ok(p, id)
		for (const a of p.steps[0].down) assert.ok(actions[a.actionId], `${id}: action ${a.actionId}`)
		for (const f of p.feedbacks) assert.ok(feedbacks[f.feedbackId], `${id}: feedback ${f.feedbackId}`)
	}
	await actions.api_DataSourceNextRow.callback({ options: { value: 'Players' } })
	await actions.api_DataSourceRefresh.callback({ options: { value: '' } })
	await actions.api_TitleNextRow.callback({ options: { input: '3' } })
	assert.deepEqual(sent, [
		['DataSourceNextRow', { Value: 'Players' }],
		['DataSourceRefresh', {}],
		['TitleNextRow', { Input: '3' }],
	])
})

test('Macro Panel (3.0.2): a button per key that presses it and looks like it', async () => {
	const st = { ...state, macros: [
		{ id: '1/1', page: 'Regie', name: '{input}', text: 'Cam 1', color: '#D21F1F', textColor: '', lit: true },
		{ id: '1/2', page: 'Regie', name: 'Wit', text: 'Wit', color: '#E8E8E8', textColor: '', lit: false },
		{ id: '2/3', page: '', name: 'REC\n{rec}', text: 'REC\n0:12', color: '', textColor: '#FFFF00', lit: false }] }
	const { structure, presets } = presetDefinitions(st)
	const t = structure.find((s) => s.id === 'macros').definitions[0]
	assert.deepEqual(t.templateValues.map((v) => v.value), ['1/1', '1/2', '2/3'])
	assert.equal(t.templateValues[2].name, '2 · REC {rec} (2/3)')
	const sent = []
	const actions = actionDefinitions(st, async (fn, p) => sent.push([fn, p]), null, () => {})
	assert.ok(actions[presets.macro_key.steps[0].down[0].actionId])
	await actions.macro_press.callback({ options: { key: '1/2', mode: 'MacroPress' } })
	await actions.macro_press.callback({ options: { key: '1/2', mode: 'MacroHold' } })
	assert.deepEqual(sent, [['MacroPress', { value: '1/2' }], ['MacroHold', { value: '1/2' }]])
	const look = (key) => feedbackDefinitions({ state: st }).macro_key.callback({ options: { key } })
	assert.deepEqual(look('1/1'), { text: 'Cam 1', bgcolor: 0xd21f1f, color: 0xffffff })
	assert.deepEqual(look('1/2'), { text: 'Wit', bgcolor: 0xe8e8e8, color: 0 })
	assert.deepEqual(look('2/3'), { text: 'REC\n0:12', bgcolor: 0x1e1e1e, color: 0xffff00 })
	assert.deepEqual(look('9/9'), {}) // a key that is gone, or an older HongMix
	assert.deepEqual(presetDefinitions(state).structure.find((s) => s.id === 'macros').definitions[0].templateValues, [])
})
