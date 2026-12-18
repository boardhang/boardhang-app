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
        <time dateTime="2026-12-14">Last updated: December 14, 2026</time>
      </p>

      <p className="mt-4 text-lg text-[var(--muted)]">
        Boardhang does very little with your data, which makes this page short. There is no
        advertising and no tracking that follows you across sites, on this site or in the app.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Page-view counts in the app</h2>
      <p className="mt-3 text-[var(--muted)]">
        The app counts page views with{' '}
        <a href="https://vercel.com/docs/analytics/privacy-policy">Vercel Web Analytics</a>, so
        we can see which screens get used. It sets no cookies and does not identify you or
        follow you between visits; we see totals, such as how many visits a screen had and from
        which country and kind of device. We send only the screen’s address, with your filters,
        the problem you have open, list ids and session invite codes removed. This content site
        does not count page views at all.
      </p>

      <h2 className="mt-10 text-xl font-semibold">The gym directory</h2>
      <p className="mt-3 text-[var(--muted)]">
        The <Link href="/gyms">gym pages</Link> on this site show a small map. The app has a
        “Find a gym” map, and a map you can use to choose your gym when you add a board. On all
        of them, the map tiles are loaded from{' '}
        <a href="https://openfreemap.org">OpenFreeMap</a>, a third party: on this site when the
        map scrolls into view, in the app when you open a map. Like any server your browser
        fetches from, it sees your IP address and which area of the map you are looking at. We
        send it nothing else, and it sets no cookies.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        “Near me” in the app asks your browser for your location only when you tap it. Your
        position is used on your own device to centre the map and sort the gyms by distance.
        It is not stored and it is not sent to us. Moving the map there does show that area to
        the tile server, as any map move does.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        You can tell us which board a gym has. When you add a board in the app, you can say
        which gym it is at. That step is optional. If you choose a gym that has no board
        listed, adding the board sends us a report: the gym, the board and its angle, and the
        hold sets if you changed them on that page. If the gym lists your kind of board
        already, nothing is sent unless you tick a box that says the listed angle or hold sets
        are wrong, or that the gym has the board at both angles. Ticking a box sends us a flag
        with the same things a report has, and which of the gym’s boards it is about.
        “Something not right? Tell us” on a gym in the map sends us a flag too: the gym, the
        board and angle you think is right if you give them, which of the gym’s boards it is
        about, and a note if you write one.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        A gym can have more than one board. Adding a further board to a gym that already
        lists one needs a sign-in, and your account id is kept with that report. If you are
        signed in and choose such a gym while adding a board, the same report is sent and the
        board is added to the gym. If you are not signed in, nothing is sent unless you tick
        the box that says the gym also has this board, which sends us a flag. “Another board
        here? Add it” on a gym in the map sends the same record as the add-board flow, without
        adding a board in your app.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        A report or a flag also carries a random id that the app makes and keeps in your
        browser. We use it to limit how many reports and flags one device can send. If you are
        signed in, your account id is stored with the report or flag too. Your name, your email
        address and your location are not sent, and choosing a gym never asks for your
        location.
      </p>
      <p className="mt-3 text-[var(--muted)]">
        A board you report is shown to everyone as “Reported by a climber”: in the app’s map,
        and on the gym’s page when it is the gym’s first board. It does not say who sent it. Flags are read only by us. We
        keep every report and flag as a record, including a report we later undo and a flag we
        have dealt with. Clearing your browser data removes the random id from your browser,
        not from records already sent. If you delete your account, the records stay and your
        account id is removed from them.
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
      <p className="mt-3 text-[var(--muted)]">
        There is one case where adding a board sends something: if you say which gym the board
        is at, the board’s setup can be sent to us as a report or a flag for that gym. Telling
        us that a gym’s listed board is not correct sends a flag too. Neither needs an account,
        with one exception: adding a further board to a gym that already lists one needs a
        sign-in. What is sent, and what we keep, is described under “The gym directory” above. If you
        do not choose a gym, adding a board sends nothing.
      </p>

      <h2 className="mt-10 text-xl font-semibold">If you sign in</h2>
      <p className="mt-3 text-[var(--muted)]">
        Signing in is optional and only needed for collaboration sessions and syncing your
        data between devices. You can sign in with an emailed code or with Google. In either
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
        on the gym pages and in the app’s gym map are served by{' '}
        <a href="https://openfreemap.org">OpenFreeMap</a>, which
        receives only what is described under “The gym directory” above. We do not sell your
        data or share it with anyone else.
      </p>

      <h2 className="mt-10 text-xl font-semibold">Getting your data out, and deleting it</h2>
      <p className="mt-3 text-[var(--muted)]">
        You can export your logbook from the app at any time — it is your climbing history and
        it should never be locked in. You can also delete your account from the account menu
        in the app. Deleting your account removes your profile, your ascents, your lists, your
        session membership and your uploaded avatar. It cannot be undone, so export anything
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
