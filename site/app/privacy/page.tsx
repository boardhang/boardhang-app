import type { Metadata } from 'next'
import Link from 'next/link'
import { og } from '@/lib/og'
import { CONTACT_EMAIL } from '@/lib/urls'

const description =
  'What Boardhang stores, what stays in your browser, and how to delete your account. No advertising, no cookies for tracking, no selling your data.'

export const metadata: Metadata = {
  title: 'Privacy',
  description,
  alternates: { canonical: '/privacy' },
  openGraph: og({ title: 'Privacy', description, url: '/privacy' }),
}

export default function Privacy() {
  return (
    <>
      <h1 className="text-3xl font-semibold">Privacy</h1>
      <p className="mt-2 text-sm text-[var(--muted)]">
        <time dateTime="2026-12-26">Last updated: December 26, 2026</time>
      </p>

      <p className="mt-4 text-lg text-[var(--muted)]">
        Boardhang does very little with your data, which makes this page short. There is no
        advertising and no tracking that follows you across sites, on this site or in the app.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Page-view counts</h2>
      <p className="mt-3 text-[var(--muted)]">
        The app and this site count page views with{' '}
        <a href="https://vercel.com/docs/analytics/privacy-policy">Vercel Web Analytics</a>, so
        we can see which screens and pages get used. It sets no cookies and does not identify
        you or follow you between visits; we see totals, such as how many visits a page had,
        which site sent you there, and from which country and kind of device. On this site we
        send the address of the page you are reading. In the app we send only the screen’s
        address, with your filters, the problem you have open, list ids and session invite
        codes removed.
      </p>

      <h2 className="mt-10 text-xl font-semibold">The gym directory</h2>
      <p className="mt-3 text-[var(--muted)]">
        The <Link href="/gyms">gym pages</Link> on this site show a small map. Its map tiles are
        loaded from <a href="https://openfreemap.org">OpenFreeMap</a>, a third party, when the
        map scrolls into view. Like any server your browser fetches from, it sees your IP
        address and which area of the map you are looking at. We send it nothing else, and it
        sets no cookies.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        The “Tell us” link on a gym page opens an email to us in your own mail app. If you send
        it, we get your email address and whatever you write. We use it to correct the gym’s
        entry and to reply to you, and for nothing else.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        The gyms themselves come from a public list of MoonBoard locations as it stood in May
        2026: a gym’s name, its position on the map and whether its board has LED lights. If an entry about your gym is wrong, or
        you want it changed or marked as closed, email{' '}
        <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a>.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Browsing needs no account</h2>
      <p className="mt-3 text-[var(--muted)]">
        If you only browse the catalog, filter problems and light them on your board, we store
        nothing about you on our servers. Your filters and sort order, your favorites, your
        recently-viewed problems, your added boards, your theme and your logbook all live in
        your own browser’s local storage on your own device. Clearing your browser data
        removes them, and they are not sent anywhere.
      </p>

      <h2 className="mt-10 text-xl font-semibold">If you sign in</h2>
      <p className="mt-3 text-[var(--muted)]">
        Signing in is optional and only needed for collaboration sessions, syncing your data
        between devices and importing your MoonBoard logbook. You can sign in with an emailed code or with Google. In either
        case we store:
      </p>
      <ul className="mt-3 list-disc space-y-2 pl-6 text-[var(--muted)]">
        <li>
          your email address — from you, or from the Google account you choose to use;
        </li>
        <li>
          the <code>@handle</code> and display name you pick, and an avatar image if you
          upload one;
        </li>
        <li>
          the content you create in the app: your logged ascents, your saved lists, the
          sessions you start or join, and any beta video you attach to a problem.
        </li>
      </ul>
      <p className="mt-3 text-[var(--muted)]">
        We use these only to run the app: to sign you in, to show your handle to the other
        climbers in a session, and to sync your own data between your devices.
      </p>

      <h2 className="mt-10 text-xl font-semibold">If you import your MoonBoard logbook</h2>
      <p className="mt-3 text-[var(--muted)]">
        The import is optional, and it needs your MoonBoard username and password. We use them
        for one thing: an import service signs in to your MoonBoard account once, reads your
        logbook and signs out. Only import from an account that is your own.
      </p>
      <ul className="mt-3 list-disc space-y-2 pl-6 text-[var(--muted)]">
        <li>
          Your login is encrypted in your browser before it is sent. Only the import service
          can open it; our database never holds a readable copy.
        </li>
        <li>
          It is deleted from our database when the import starts, when you cancel, or after 24
          hours if the import has not started. The import service deletes its own copy, and its
          working files, when the import ends. A database backup can hold the encrypted copy
          for a while longer.
        </li>
        <li>
          What we keep is the climbs, with their dates, tries, grades and comments, and a record
          of each import: when you asked, how it ended and how many climbs it brought. Your
          MoonBoard comments come along as notes only you can see.
        </li>
        <li>
          You can remove your imported climbs again with one button, in the app’s settings.
          They leave your logbook and their comments are deleted. The entries, marked as
          deleted, and the record of the import stay in our database until you delete your
          account.
        </li>
      </ul>
      <p className="mt-3 text-[var(--muted)]">
        Boardhang is not made or endorsed by Moon Climbing. If you would rather not share your
        login, you can ask Moon Climbing for a copy of your data instead; the app’s import
        screen helps you write that request.
      </p>

      <h2 className="mt-10 text-xl font-semibold">What other people can see</h2>
      <p className="mt-3 text-[var(--muted)]">
        Be aware of two things. Your handle, display name and avatar are readable by any
        signed-in Boardhang user — that is what makes handles findable and sessions work — and
        uploaded avatar images are served from a public URL. Inside a session, the other
        members see which problems you have sent or tried. Your logbook itself is not public.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Who processes it</h2>
      <p className="mt-3 text-[var(--muted)]">
        Sign-in, the database and file storage are provided by{' '}
        <a href="https://supabase.com">Supabase</a>. This site and the app are hosted by{' '}
        <a href="https://vercel.com">Vercel</a>. Both process data on our behalf. The map tiles
        on the gym pages are served by{' '}
        <a href="https://openfreemap.org">OpenFreeMap</a>, which
        receives only what is described under “The gym directory” above. We do not sell your
        data or share it with anyone else.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Getting your data out, and deleting it</h2>
      <p className="mt-3 text-[var(--muted)]">
        You can export your logbook from the app at any time — it is your climbing history and
        it should never be locked in. You can also delete your account from the account menu
        in the app. Deleting your account removes your profile, your ascents, your lists, your
        session membership, your uploaded avatar and everything from a MoonBoard import. It cannot be undone, so export anything
        you want to keep first.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        If you would rather we did it for you, or you want to know what we hold about you,
        email <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a> and we will sort it out.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Questions</h2>
      <p className="mt-3 text-[var(--muted)]">
        Email <a href={`mailto:${CONTACT_EMAIL}`}>{CONTACT_EMAIL}</a>, or{' '}
        <a href="https://github.com/boardhang/boardhang-app/issues">open an issue</a> if it is
        something other people would benefit from seeing answered. Boardhang is{' '}
        <Link href="/about">an unofficial project built by two climbers</Link>, and the whole
        app is <a href="https://github.com/boardhang/boardhang-app">open source</a> — if you
        want to check any of the above, you can read the code.
      </p>
    </>
  )
}
