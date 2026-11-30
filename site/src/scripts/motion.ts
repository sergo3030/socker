import gsap from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import Lenis from 'lenis';

gsap.registerPlugin(ScrollTrigger);

/** Smooth scroll (Lenis, driven by the GSAP ticker), the hero entrance and the section reveals. */
export function startMotion(): void {
  // One driver for Lenis: the GSAP ticker, so ScrollTrigger and Lenis share each frame.
  const lenis = new Lenis({ autoRaf: false, anchors: true });
  lenis.on('scroll', ScrollTrigger.update);
  gsap.ticker.add((time) => lenis.raf(time * 1000));
  gsap.ticker.lagSmoothing(0);

  const mm = gsap.matchMedia();
  mm.add(
    { motion: '(prefers-reduced-motion: no-preference)', reduce: '(prefers-reduced-motion: reduce)' },
    (context) => {
      const { reduce } = context.conditions as { motion: boolean; reduce: boolean };
      const hero = document.querySelector<HTMLElement>('[data-hero]');
      if (!hero) return;
      const q = gsap.utils.selector(hero);

      if (reduce) {
        gsap.set(q('[data-enter]'), { autoAlpha: 1 });
        return;
      }

      // Below the hero: headings and text rise in once; rows and cards follow in small batches.
      gsap.utils.toArray<HTMLElement>('[data-reveal]').forEach((el) => {
        gsap.from(el, {
          autoAlpha: 0,
          y: 24,
          duration: 0.8,
          ease: 'power3.out',
          scrollTrigger: { trigger: el, start: 'top 90%', once: true },
        });
      });
      gsap.set('[data-row], [data-card]', { autoAlpha: 0, y: 32 });
      ScrollTrigger.batch('[data-row], [data-card]', {
        start: 'top 90%',
        once: true,
        onEnter: (els) => gsap.to(els, { autoAlpha: 1, y: 0, duration: 0.8, stagger: 0.1, ease: 'power3.out' }),
      });

      const tl = gsap.timeline({ defaults: { ease: 'power3.out' } });
      tl.fromTo(q('[data-enter="nav"]'), { autoAlpha: 0, y: -12 }, { autoAlpha: 1, y: 0, duration: 0.6 })
        .fromTo(
          q('[data-letter]'),
          { autoAlpha: 0, yPercent: 40 },
          { autoAlpha: 1, yPercent: 0, duration: 0.7, stagger: 0.06 },
          '-=0.3',
        )
        .fromTo(
          q('[data-enter="mascot"]'),
          { autoAlpha: 0, y: -80, rotation: -8, scale: 0.92 },
          { autoAlpha: 1, y: 0, rotation: 0, scale: 1, duration: 1.1, ease: 'back.out(1.6)' },
          '-=0.45',
        )
        .fromTo(
          q('[data-enter="tag"]'),
          { autoAlpha: 0, scale: 0.6 },
          { autoAlpha: 1, scale: 1, duration: 0.5, stagger: 0.08, ease: 'back.out(2)' },
          '-=0.5',
        )
        .fromTo(
          q('[data-enter="copy"]'),
          { autoAlpha: 0, y: 16 },
          { autoAlpha: 1, y: 0, duration: 0.6, stagger: 0.08 },
          '-=0.6',
        );

      // The tags drift twice and settle, so nothing keeps moving on the first screen.
      tl.add(() => {
        gsap.to(q('[data-enter="tag"]'), {
          y: (i: number) => (i % 2 ? 6 : -6),
          duration: 1.4,
          ease: 'sine.inOut',
          repeat: 3,
          yoyo: true,
          stagger: 0.15,
        });
      });

      return () => tl.kill();
    },
  );

  // Fonts and lazy images change the page height; measure the triggers again once they are in.
  document.fonts?.ready.then(() => ScrollTrigger.refresh());
  window.addEventListener('load', () => ScrollTrigger.refresh());
}
