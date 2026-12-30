/* Self-hosted checkout: the pricing buttons on every homepage, and /checkout-complete.html.
 *
 * Pricing buttons carry data-checkout + data-price-id. A click opens
 * #checkoutDialog: the buyer gives an email and passes Turnstile, the gate
 * (debian-apt-gate) creates a Stripe Checkout Session with ui_mode=elements
 * and returns its client_secret, and the Stripe Payment Element is mounted
 * here. Stripe redirects to /checkout-complete.html?session_id=cs_... after
 * payment, where the status is read back from the gate. Access is granted by
 * Stripe's webhook to the gate, never by this file.
 *
 * Stripe.js is the "endive" generation, matching the gate's Stripe-Version
 * 2026-12-16.endive: stripe.initCheckoutElementsSdk(), and confirm() lives on
 * the actions object returned by checkout.loadActions().
 *
 * Stripe.js and Turnstile are only fetched when the dialog opens, so a visit
 * that never opens it never talks to either.
 */
(function () {
  'use strict';

  var STORE = 'deb-griffo-checkout';
  var EMAIL_RULE = /^[^\s@]+@[^\s@.]+(\.[^\s@.]+)*\.[^\s@.]{2,}$/;

  var gtagEvent = function (name, params) {
    if (typeof window.gtag === 'function') { window.gtag('event', name, params || {}); }
  };
  var ttics = function (name, value) {
    if (typeof window.ttics === 'function') { window.ttics(name, value); }
  };
  var remember = function (data) {
    try { localStorage.setItem(STORE, JSON.stringify(data)); } catch (e) {}
  };
  var recall = function () {
    try { return JSON.parse(localStorage.getItem(STORE) || 'null'); } catch (e) { return null; }
  };

  // A page restored from the back/forward cache could show a payment form
  // that was already paid; start it again.
  window.addEventListener('pageshow', function (e) { if (e.persisted) { location.reload(); } });

  var dialog = document.getElementById('checkoutDialog');
  if (dialog && typeof dialog.showModal === 'function') { initDialog(dialog); }
  var status = document.getElementById('checkoutStatus');
  if (status) { initStatus(status); }

  // ── The checkout dialog ──
  function initDialog(dlg) {
    var cfg = dlg.dataset;
    var form = dlg.querySelector('[data-checkout-form]');
    var email = dlg.querySelector('#checkoutEmail');
    var cont = dlg.querySelector('[data-checkout-continue]');
    var errorBox = dlg.querySelector('[data-checkout-error]');
    var payErrorBox = dlg.querySelector('[data-checkout-pay-error]');
    var captchaBox = dlg.querySelector('[data-checkout-captcha]');
    var payBtn = dlg.querySelector('[data-checkout-pay]');
    var messages = dlg.querySelector('[data-checkout-messages]');
    var stepEmail = dlg.querySelector('[data-checkout-step="email"]');
    var stepPay = dlg.querySelector('[data-checkout-step="pay"]');

    var plan = null;      // { id, priceId, name, price, period, amount }
    var token = null;     // Turnstile token, single use
    var widget = null;
    var sending = false;
    var paying = false;
    var attempt = 0;      // bumps on every new session, so stale async work is dropped
    var element = null;
    var actions = null;
    var stripe = null;
    var stripePromise = null;

    // Offer prices end with the promotion: at the end instant the regular
    // price id replaces the offer one, as site.js does for the payment links.
    var promo = document.querySelector('[data-promo-end]');
    var promoEnd = promo ? Date.parse(promo.dataset.promoEnd) : NaN;
    var priceIdOf = function (btn) {
      if (btn.dataset.regularPriceId && !(promoEnd > Date.now())) { return btn.dataset.regularPriceId; }
      return btn.dataset.priceId;
    };

    var showMessage = function (box, code) {
      var match = messages.content.querySelector('[data-code="' + code + '"]')
        || messages.content.querySelector('[data-code="GENERIC"]');
      box.textContent = '';
      Array.prototype.forEach.call(match.childNodes, function (n) { box.appendChild(n.cloneNode(true)); });
      box.hidden = false;
    };
    var showText = function (box, text) { box.textContent = text; box.hidden = false; };

    var validEmail = function () {
      var a = email.value.trim();
      return a.length <= 256 && EMAIL_RULE.test(a);
    };
    var updateContinue = function () {
      cont.disabled = sending || !token || !validEmail();
      email.setAttribute('aria-invalid', email.value.trim() && !validEmail() ? 'true' : 'false');
    };

    // ── Turnstile ──
    var renderCaptcha = function () {
      if (!window.turnstile || widget !== null) { return; }
      captchaBox.textContent = '';
      widget = window.turnstile.render(captchaBox, {
        sitekey: cfg.sitekey,
        size: 'flexible',               // full width, like the field and button around it
        language: cfg.lang || 'auto',
        theme: document.documentElement.getAttribute('data-theme') || 'auto',
        callback: function (t) { token = t; updateContinue(); },
        'expired-callback': function () { token = null; updateContinue(); },
        'error-callback': function () { token = null; updateContinue(); showMessage(errorBox, 'CAPTCHA_FAILED'); }
      });
    };
    var resetCaptcha = function () {
      token = null;
      if (widget !== null && window.turnstile) { window.turnstile.reset(widget); }
      updateContinue();
    };
    var loadCaptcha = function () {
      if (window.turnstile) { renderCaptcha(); return; }
      if (document.getElementById('turnstileScript')) { return; }
      window.__dagCheckoutTurnstile = renderCaptcha;
      var s = document.createElement('script');
      s.id = 'turnstileScript';
      s.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=__dagCheckoutTurnstile';
      s.async = true;
      s.onerror = function () { s.remove(); showMessage(errorBox, 'GENERIC'); };
      document.head.appendChild(s);
    };

    // ── Stripe.js, loaded once, from js.stripe.com only ──
    var loadStripe = function () {
      if (stripePromise) { return stripePromise; }
      stripePromise = new Promise(function (resolve, reject) {
        if (window.Stripe) { resolve(window.Stripe); return; }
        var s = document.createElement('script');
        s.src = cfg.stripeJs;
        s.onload = function () { window.Stripe ? resolve(window.Stripe) : reject(new Error('no Stripe')); };
        s.onerror = function () { s.remove(); stripePromise = null; reject(new Error('blocked')); };
        document.head.appendChild(s);
      });
      return stripePromise;
    };

    // The Payment Element lives in Stripe's iframe and cannot see our CSS
    // variables or @font-face rules, so the resolved values are handed over,
    // and the site's own Montserrat is passed by URL (system-ui if it fails).
    var FONTS = [400, 500].map(function (w) {
      return { family: 'Montserrat', weight: String(w),
               src: 'url(' + location.origin + '/assets/fonts/Montserrat-' + (w === 400 ? 'Regular' : 'Medium') + '.latin.woff2)' };
    });
    var appearance = function () {
      var css = getComputedStyle(document.documentElement);
      var v = function (name, fallback) { return css.getPropertyValue(name).trim() || fallback; };
      var dark = css.getPropertyValue('color-scheme').trim() === 'dark';
      return {
        theme: dark ? 'night' : 'stripe',
        variables: {
          colorPrimary: v('--link', '#C2094B'),
          colorText: v('--ivory', '#16131B'),
          colorTextSecondary: v('--slate-light', '#5A5462'),
          colorBackground: v('--base-deep', '#FBF9F7'),
          colorDanger: v('--lose', '#D23434'),
          fontFamily: "'Montserrat', system-ui, sans-serif",
          borderRadius: '12px'
        }
      };
    };

    var teardownPayment = function () {
      attempt++;
      if (element) { try { element.destroy(); } catch (e) {} }
      element = null;
      actions = null;
      paying = false;
      payBtn.disabled = true;
      payBtn.textContent = payBtn.dataset.label;
      payErrorBox.hidden = true;
    };

    var showStep = function (which) {
      stepEmail.hidden = which !== 'email';
      stepPay.hidden = which !== 'pay';
    };

    var backToEmail = function (code) {
      teardownPayment();
      showStep('email');
      resetCaptcha();
      if (code) { showMessage(errorBox, code); }
    };

    var open = function (btn) {
      var card = btn.closest('.pricing-card');
      var price = card && card.querySelector('.price-value[data-amount]');
      var tier = card && card.querySelector('.pricing-tier');
      var period = card && card.querySelector('.price-period');
      plan = {
        id: btn.dataset.plan,
        priceId: priceIdOf(btn),
        name: tier ? tier.textContent.trim() : btn.textContent.trim(),
        price: price ? price.textContent.trim() : '',
        period: period ? period.textContent.trim() : '',
        amount: price ? Number(price.dataset.amount) : undefined
      };
      dlg.querySelectorAll('[data-checkout-plan]').forEach(function (el) { el.textContent = plan.name; });
      dlg.querySelector('[data-checkout-price]').textContent = plan.price;
      dlg.querySelector('[data-checkout-period]').textContent = plan.period;
      teardownPayment();
      showStep('email');
      errorBox.hidden = true;
      dlg.showModal();
      loadCaptcha();
      updateContinue();
      setTimeout(function () { email.focus({ preventScroll: true }); }, 60);
      // Same shape as site.js sends for the payment links, so the two lanes compare.
      gtagEvent('begin_checkout', {
        currency: 'EUR', value: plan.amount,
        items: [{ item_id: plan.id, item_name: plan.name }]
      });
      ttics('begin_checkout', plan.id);
    };

    var startPayment = function (clientSecret) {
      var mine = ++attempt;
      var sessionId = clientSecret.split('_secret_')[0];
      remember({ session: sessionId, plan: plan.id, price_id: plan.priceId, name: plan.name,
                 lang: document.documentElement.lang || 'en', at: Date.now() });
      dlg.querySelector('[data-checkout-email]').textContent = email.value.trim();
      showStep('pay');
      return loadStripe().then(function (Stripe) {
        if (mine !== attempt) { return; }
        stripe = stripe || Stripe(cfg.pk);
        var checkout = stripe.initCheckoutElementsSdk({
          clientSecret: clientSecret,
          elementsOptions: { appearance: appearance(), fonts: FONTS }
        });
        checkout.on('change', function (session) {
          if (mine === attempt && !paying) { payBtn.disabled = !session.canConfirm; }
        });
        element = checkout.createPaymentElement();
        element.mount('#checkoutPayment');
        return checkout.loadActions().then(function (loaded) {
          if (mine !== attempt) { return; }
          if (!loaded || loaded.type !== 'success') {
            throw new Error((loaded && loaded.error && loaded.error.message) || 'loadActions failed');
          }
          actions = loaded.actions;
          var session = actions.getSession();
          if (session && session.total && session.total.total && session.total.total.amount) {
            payBtn.dataset.label = (payBtn.dataset.payTemplate || 'Pay {amount}').replace('{amount}', session.total.total.amount);
            payBtn.textContent = payBtn.dataset.label;
          }
          payBtn.disabled = !(session && session.canConfirm);
        });
      }).catch(function (err) {
        if (mine !== attempt) { return; }
        backToEmail(err && err.message === 'blocked' ? 'STRIPE_BLOCKED' : 'STRIPE_FAILED');
      });
    };

    // ── open / close ──
    document.addEventListener('click', function (e) {
      var btn = e.target.closest && e.target.closest('[data-checkout][data-price-id]');
      if (btn) { e.preventDefault(); open(btn); return; }
      var closer = e.target.closest && e.target.closest('[data-checkout-close]');
      if (closer && dlg.contains(closer)) {
        dlg.close();
        if (closer.hasAttribute('data-checkout-reload')) { location.reload(); }
      }
    });
    dlg.addEventListener('click', function (e) { if (e.target === dlg) { dlg.close(); } });
    dlg.addEventListener('close', function () { if (!paying) { teardownPayment(); } });
    dlg.querySelector('[data-checkout-back]').addEventListener('click', function () { backToEmail(null); });

    email.addEventListener('input', function () { errorBox.hidden = true; updateContinue(); });
    email.addEventListener('blur', function () {
      if (email.value.trim() && !validEmail()) { showMessage(errorBox, 'INVALID_EMAIL'); }
    });

    // ── step 1: email + Turnstile -> session ──
    form.addEventListener('submit', function (e) {
      e.preventDefault();
      if (sending) { return; }
      if (!validEmail()) { showMessage(errorBox, 'INVALID_EMAIL'); email.focus(); return; }
      if (!token) { showMessage(errorBox, 'CAPTCHA_FAILED'); return; }
      if (!/^pk_(test|live)_/.test(cfg.pk || '')) {
        if (window.console) { console.warn('checkout: no Stripe publishable key on this page (data-pk); request not sent'); }
        showMessage(errorBox, 'NOT_CONFIGURED'); return;
      }

      sending = true;
      errorBox.hidden = true;
      cont.textContent = cont.dataset.sending;
      updateContinue();
      var used = token;
      var done = function (code) {
        sending = false;
        cont.textContent = cont.dataset.label;
        resetCaptcha();                 // a token works once, whatever happened
        if (code) { showMessage(errorBox, code); }
      };

      fetch(cfg.api, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        credentials: 'omit',
        body: JSON.stringify({ price_id: plan.priceId, email: email.value.trim(), turnstile_token: used })
      }).then(function (r) {
        if (r.status === 200) {
          return r.json().then(function (body) {
            if (!body || typeof body.client_secret !== 'string') { done('GENERIC'); return; }
            done(null);
            return startPayment(body.client_secret);
          }, function () { done('GENERIC'); });
        }
        if (r.status === 422) {
          return r.json().then(function (errors) {
            var code = Array.isArray(errors) && errors[0] && errors[0].code;
            done(code || 'GENERIC');
          }, function () { done('GENERIC'); });
        }
        done({ 404: 'NOT_CONFIGURED', 429: 'RATE_LIMITED', 502: 'STRIPE_FAILED' }[r.status] || 'GENERIC');
      }).catch(function () { done('NETWORK'); });   // fetch rejects only on network/CORS failure
    });

    // ── step 2: pay ──
    payBtn.addEventListener('click', function () {
      if (!actions || paying) { return; }
      paying = true;
      payBtn.disabled = true;
      payBtn.textContent = payBtn.dataset.sending;
      payErrorBox.hidden = true;
      var mine = attempt;
      Promise.resolve().then(function () { return actions.confirm(); })
        .catch(function (error) { return { type: 'error', error: error }; })
        .then(function (result) {
          if (mine !== attempt) { return; }
          if (result && result.type === 'success') { return; }   // Stripe redirects to return_url
          paying = false;
          payBtn.textContent = payBtn.dataset.label;
          payBtn.disabled = false;
          var err = (result && result.error) || {};
          var text = String(err.message || '');
          if (/expired/i.test(err.code || '') || /expired/i.test(text)) { backToEmail('EXPIRED'); return; }
          if (text) { showText(payErrorBox, text); } else { showMessage(payErrorBox, 'GENERIC'); }
        });
    });
  }

  // ── The return page ──
  function initStatus(root) {
    // Stripe returns every buyer to this one English URL; show the page in
    // the language of the homepage they started checkout from.
    var started = recall();
    var lang = started && started.lang;
    if (lang && lang !== document.documentElement.lang) {
      var tpl = document.querySelector('template[data-checkout-lang="' + lang + '"]');
      if (tpl) {
        root.textContent = '';
        root.appendChild(tpl.content.cloneNode(true));
        document.documentElement.lang = lang;
        if (tpl.dataset.title) { document.title = tpl.dataset.title; }
      }
    }
    var show = function (state) {
      root.querySelectorAll('[data-checkout-state]').forEach(function (el) {
        el.hidden = el.dataset.checkoutState !== state;
      });
    };
    var id = new URLSearchParams(location.search).get('session_id') || '';
    if (!/^cs_[A-Za-z0-9_]+$/.test(id)) { show('unknown'); return; }

    var tries = 0;
    var check = function () {
      fetch(root.dataset.api + '/' + encodeURIComponent(id), { credentials: 'omit' })
        .then(function (r) { return r.ok ? r.json() : Promise.reject(r.status); })
        .then(function (s) {
          if (s.status === 'complete' && (s.payment_status === 'paid' || s.payment_status === 'no_payment_required')) {
            show('paid');
            purchase(id, s);
          } else if (s.status === 'complete') {
            show('processing');
          } else {
            show('unpaid');
          }
        })
        .catch(function (code) {
          // a 502 is Stripe being slow: try twice more before giving up
          if (code === 502 && ++tries < 3) { setTimeout(check, 1500 * tries); return; }
          show('unknown');
        });
    };
    check();
  }

  // GA4 recommended purchase event, once per session id (a reload of the
  // return page must not count the sale twice). amount_total and currency
  // come from the gate once that release is out; until then they are absent.
  function purchase(id, s) {
    var key = 'deb-griffo-purchase-' + id;
    try { if (localStorage.getItem(key)) { return; } localStorage.setItem(key, '1'); } catch (e) {}
    var stored = recall();
    var plan = stored && stored.session === id ? stored : null;
    var params = { transaction_id: id };
    if (typeof s.amount_total === 'number') { params.value = s.amount_total / 100; }
    if (typeof s.currency === 'string') { params.currency = s.currency.toUpperCase(); }
    if (plan) { params.items = [{ item_id: plan.plan, item_name: plan.name }]; }
    gtagEvent('purchase', params);
    ttics('purchase', plan ? plan.plan : undefined);
  }
})();
