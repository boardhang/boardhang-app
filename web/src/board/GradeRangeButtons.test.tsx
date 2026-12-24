import { useState } from 'react'
import { act, fireEvent, render, screen } from '@testing-library/react'
import { describe, expect, it, vi } from 'vitest'
import { GradeRangeButtons } from './GradeRangeButtons'
import { tapGrade, type GradeRange } from './gradeRange'
import { FONT_GRADES } from './grades'

const ord = (grade: string) => FONT_GRADES.indexOf(grade)
const SPAN: GradeRange = [ord('6A+'), ord('8A')]

describe('tapGrade', () => {
  it('goes from nothing to one grade to a range, in either direction', () => {
    expect(tapGrade(null, 8, SPAN)).toEqual([8, 8])
    expect(tapGrade([8, 8], 11, SPAN)).toEqual([8, 11])
    expect(tapGrade([8, 8], 5, SPAN)).toEqual([5, 8])
  })

  it('clears a lone grade, and starts over from a range', () => {
    expect(tapGrade([8, 8], 8, SPAN)).toBeNull()
    expect(tapGrade([8, 11], 9, SPAN)).toEqual([9, 9])
    expect(tapGrade([8, 11], 8, SPAN)).toEqual([8, 8])
  })

  it('treats the whole span as no filter', () => {
    expect(tapGrade([SPAN[0], SPAN[0]], SPAN[1], SPAN)).toBeNull()
  })

  it('does not extend from a grade that has no button', () => {
    expect(tapGrade([ord('8B'), ord('8B')], 8, SPAN)).toEqual([8, 8])
  })
})

const pressed = () => screen.queryAllByRole('button', { pressed: true }).map((b) => b.textContent)
const tap = (name: string) => fireEvent.click(screen.getByRole('button', { name }))

describe('GradeRangeButtons', () => {
  it('offers one button per grade in the span and fills in a tapped range', () => {
    function Host() {
      const [value, setValue] = useState<GradeRange | null>(null)
      return <GradeRangeButtons span={SPAN} value={value} onChange={setValue} />
    }
    render(<Host />)
    expect(screen.getAllByRole('button').map((b) => b.textContent)).toEqual(
      FONT_GRADES.slice(SPAN[0], SPAN[1] + 1),
    )
    tap('7A')
    expect(pressed()).toEqual(['7A'])
    tap('6C')
    expect(pressed()).toEqual(['6C', '6C+', '7A'])
  })

  it('extends the first tap even when the parent has not caught up yet', () => {
    const onChange = vi.fn()
    const { rerender } = render(<GradeRangeButtons span={SPAN} value={null} onChange={onChange} />)
    tap('6C')
    tap('7A')
    expect(onChange).toHaveBeenLastCalledWith([ord('6C'), ord('7A')])

    // Once the parent has caught up, clearing from outside wins over the held taps.
    rerender(<GradeRangeButtons span={SPAN} value={[ord('6C'), ord('7A')]} onChange={onChange} />)
    rerender(<GradeRangeButtons span={SPAN} value={null} onChange={onChange} />)
    expect(pressed()).toEqual([])
  })

  it('lets go of a tap the parent never takes', () => {
    vi.useFakeTimers()
    try {
      render(<GradeRangeButtons span={SPAN} value={null} onChange={() => {}} />)
      tap('7A')
      expect(pressed()).toEqual(['7A'])
      act(() => void vi.advanceTimersByTime(1000))
      expect(pressed()).toEqual([])
    } finally {
      vi.useRealTimers()
    }
  })
})
