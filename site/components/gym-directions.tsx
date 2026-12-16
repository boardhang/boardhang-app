'use client'

// Directions to a gym: one button on its page ("Get directions"), one text link in its row
// in a list of gyms ("Directions"). Either is a plain link to Google Maps, so it works with
// scripting off and on any device. On an Apple device, which also has Apple Maps, a tap
// opens a small chooser between the two instead.

import { useRef, type MouseEvent } from 'react'

/** iPhone, iPad and Mac: the devices that come with Apple Maps. An iPad says it is a Mac. */
export function hasAppleMaps(userAgent: string): boolean {
  return /iPhone|iPad|iPod|Macintosh/.test(userAgent)
}

const choice =
  'flex items-center justify-between rounded-xl border border-[var(--border)] px-4 py-3.5 font-medium !text-[var(--foreground)] no-underline hover:no-underline hover:bg-[var(--border)]/30'

function Arrow() {
  return (
    <svg viewBox="0 0 24 24" aria-hidden className="size-4 fill-current">
      <path d="M21.7 2.3a1 1 0 0 0-1.05-.23l-18 7a1 1 0 0 0-.03 1.85l7.3 3.16 3.16 7.3a1 1 0 0 0 .92.62h.03a1 1 0 0 0 .9-.65l7-18a1 1 0 0 0-.23-1.05Z" />
    </svg>
  )
}

const button =
  'inline-flex items-center gap-2 rounded-lg border border-[var(--border)] px-4 py-2 text-sm font-medium !text-[var(--foreground)] no-underline hover:no-underline hover:bg-[var(--border)]/30'

export function GymDirections({
  gymName,
  google,
  apple,
  variant = 'button',
  className = '',
}: {
  gymName: string
  google: string
  apple: string
  /** `button` on the gym's page; `link`, plain text, in a row of a list. */
  variant?: 'button' | 'link'
  className?: string
}) {
  const dialog = useRef<HTMLDialogElement>(null)

  const open = (event: MouseEvent) => {
    const el = dialog.current
    // Without Apple Maps there is nothing to choose: the link goes to Google Maps.
    if (!el || typeof el.showModal !== 'function' || !hasAppleMaps(navigator.userAgent)) return
    event.preventDefault()
    el.showModal()
  }
  const close = () => dialog.current?.close()

  return (
    <div className={className}>
      {variant === 'button' ? (
        <a href={google} rel="noopener" onClick={open} className={button}>
          <Arrow />
          Get directions
        </a>
      ) : (
        <a href={google} rel="noopener" onClick={open}>
          Directions
        </a>
      )}
      <dialog
        ref={dialog}
        aria-label={`Directions to ${gymName}`}
        // A tap outside the box lands on the dialog itself, which is the backdrop.
        onClick={(event) => event.target === event.currentTarget && close()}
        // Its own text size and weight: in a list row it sits inside smaller, heavier text.
        className="m-auto mb-0 w-full max-w-none rounded-t-2xl border border-[var(--border)] bg-[var(--background)] p-0 text-base font-normal text-[var(--foreground)] backdrop:bg-black/60 sm:mb-auto sm:max-w-sm sm:rounded-2xl"
      >
        <div className="p-5 pb-[max(1.25rem,env(safe-area-inset-bottom))]">
          <p className="text-lg font-semibold">Get directions</p>
          <p className="mt-0.5 text-sm text-[var(--muted)]">Open {gymName} in</p>
          <div className="mt-4 grid gap-2">
            <a href={apple} rel="noopener" onClick={close} className={choice}>
              Apple Maps <span aria-hidden>→</span>
            </a>
            <a href={google} rel="noopener" onClick={close} className={choice}>
              Google Maps <span aria-hidden>→</span>
            </a>
          </div>
          <button
            type="button"
            onClick={close}
            className="mt-3 w-full rounded-xl px-4 py-3 text-sm font-medium text-[var(--muted)] hover:bg-[var(--border)]/30"
          >
            Cancel
          </button>
        </div>
      </dialog>
    </div>
  )
}
