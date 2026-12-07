(() => {
  "use strict";
  const cloud = window.MARKYS_CLOUD;
  const client = cloud.client;
  const root = document.documentElement;
  const localMode = !!window.MARKYS_LOCAL_MODE;
  const params = new URLSearchParams(location.search);
  const publicMode = params.get("painel") === "1" || location.pathname === "/sala" || location.pathname === "/sala/";
  const financeMode = location.pathname === "/financeiro" || location.pathname === "/financeiro.html";
  const professionalMode = ["/consultorio", "/consultorio/","/consultorio.html"].includes(location.pathname);
  const hashParams = new URLSearchParams(location.hash.replace(/^#/, ""));
  const authFlow = hashParams.get("type") || params.get("flow") || "";
  let overlay = null;

  function cleanAuthUrl() {
    const clean = location.pathname + location.search;
    history.replaceState({}, document.title, clean);
  }

  function showAccessMessage(message) {
    if (overlay) overlay.remove();
    overlay = document.createElement("div");
    overlay.className = "markys-sga-auth-overlay";
    overlay.innerHTML = `
      <section class="markys-sga-auth-card" aria-labelledby="markys-sga-auth-title">
        <img src="/markys-sga.svg" alt="MARKYS SGA" class="markys-sga-auth-logo">
        <h1 id="markys-sga-auth-title">Sala de espera</h1>
        <p id="markys-sga-auth-info"></p>
      </section>`;
    document.body.appendChild(overlay);
    overlay.querySelector("#markys-sga-auth-info").textContent = message;
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
  }

  function showPasswordSetup(message) {
    if (overlay) overlay.remove();
    overlay = document.createElement("div");
    overlay.className = "markys-sga-auth-overlay";
    overlay.innerHTML = `
      <section class="markys-sga-auth-card" aria-labelledby="markys-sga-auth-title">
        <img src="/markys-sga.svg" alt="MARKYS SGA" class="markys-sga-auth-logo">
        <h1 id="markys-sga-auth-title">Definir senha</h1>
        <p>Crie uma senha para acessar o MARKYS SGA. Use pelo menos 8 caracteres.</p>
        <form id="markys-sga-password-form">
          <label for="markys-sga-new-password">Nova senha</label>
          <input id="markys-sga-new-password" name="password" type="password" autocomplete="new-password" minlength="8" required>
          <label for="markys-sga-confirm-password">Confirmar senha</label>
          <input id="markys-sga-confirm-password" name="confirm" type="password" autocomplete="new-password" minlength="8" required>
          <button type="submit" class="markys-sga-auth-submit">Salvar senha</button>
          <div class="markys-sga-auth-message" id="markys-sga-password-message" role="alert"></div>
        </form>
      </section>`;
    document.body.appendChild(overlay);
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
    const form = overlay.querySelector("#markys-sga-password-form");
    const messageBox = overlay.querySelector("#markys-sga-password-message");
    if (message) messageBox.textContent = message;
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const button = form.querySelector("button");
      const password = form.elements.password.value;
      if (password.length < 8) {
        messageBox.textContent = "A senha deve ter pelo menos 8 caracteres.";
        return;
      }
      if (password !== form.elements.confirm.value) {
        messageBox.textContent = "As senhas não coincidem.";
        return;
      }
      button.disabled = true;
      button.textContent = "Salvando...";
      messageBox.textContent = "";
      try {
        const { error } = await client.auth.updateUser({ password });
        if (error) throw error;
        await client.auth.signOut();
        cleanAuthUrl();
        showLogin("Senha criada com sucesso. Entre com seu e-mail e a nova senha.");
      } catch (error) {
        messageBox.textContent = error.message || "Não foi possível salvar a senha. Abra novamente o link recebido por e-mail.";
      } finally {
        button.disabled = false;
        button.textContent = "Salvar senha";
      }
    });
  }

  function showRecovery(message) {
    if (overlay) overlay.remove();
    overlay = document.createElement("div");
    overlay.className = "markys-sga-auth-overlay";
    overlay.innerHTML = `
      <section class="markys-sga-auth-card" aria-labelledby="markys-sga-auth-title">
        <img src="/markys-sga.svg" alt="MARKYS SGA" class="markys-sga-auth-logo">
        <h1 id="markys-sga-auth-title">Esqueci a senha</h1>
        <p>Informe seu e-mail. Enviaremos um link para criar uma nova senha.</p>
        <form id="markys-sga-recovery-form">
          <label for="markys-sga-recovery-email">E-mail</label>
          <input id="markys-sga-recovery-email" name="email" type="email" autocomplete="username" required>
          <button type="submit" class="markys-sga-auth-submit">Enviar link</button>
          <button type="button" id="markys-sga-back-login" class="markys-sga-auth-submit" style="margin-top:8px;background:#647780">Voltar ao login</button>
          <div class="markys-sga-auth-message" id="markys-sga-recovery-message" role="alert"></div>
        </form>
      </section>`;
    document.body.appendChild(overlay);
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
    const form = overlay.querySelector("#markys-sga-recovery-form");
    const messageBox = overlay.querySelector("#markys-sga-recovery-message");
    if (message) messageBox.textContent = message;
    overlay.querySelector("#markys-sga-back-login").addEventListener("click", () => showLogin(""));
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const button = form.querySelector('button[type="submit"]');
      button.disabled = true;
      button.textContent = "Enviando...";
      messageBox.textContent = "";
      try {
        const email = form.elements.email.value.trim();
        const redirectTo = location.origin + location.pathname + "?flow=recovery";
        const { error } = await client.auth.resetPasswordForEmail(email, { redirectTo });
        if (error) throw error;
        messageBox.textContent = "Se o e-mail estiver cadastrado, você receberá um link para definir uma nova senha.";
      } catch (error) {
        messageBox.textContent = error.message || "Não foi possível enviar o link. Tente novamente.";
      } finally {
        button.disabled = false;
        button.textContent = "Enviar link";
      }
    });
  }

  function showLogin(message) {
    if (overlay) overlay.remove();
    overlay = document.createElement("div");
    overlay.className = "markys-sga-auth-overlay";
    overlay.innerHTML = `
      <section class="markys-sga-auth-card" aria-labelledby="markys-sga-auth-title">
        <img src="/markys-sga.svg" alt="MARKYS SGA" class="markys-sga-auth-logo">
        <h1 id="markys-sga-auth-title">MARKYS SGA</h1>
        <p>Acesse sua conta para entrar no aplicativo.</p>
        <form id="markys-sga-auth-form">
          <label for="markys-sga-auth-email">E-mail</label>
          <input id="markys-sga-auth-email" name="email" type="email" autocomplete="username" required>
          <label for="markys-sga-auth-password">Senha</label>
          <input id="markys-sga-auth-password" name="password" type="password" autocomplete="current-password" required>
          <button type="submit" class="markys-sga-auth-submit">Entrar</button>
          <button type="button" id="markys-sga-forgot-password" class="markys-sga-auth-submit" style="margin-top:8px;background:#647780">Esqueci a senha</button>
          <div class="markys-sga-auth-message" id="markys-sga-auth-message" role="alert"></div>
        </form>
      </section>`;
    document.body.appendChild(overlay);
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
    if (message) overlay.querySelector("#markys-sga-auth-message").textContent = message;
    const form = overlay.querySelector("#markys-sga-auth-form");
    overlay.querySelector("#markys-sga-forgot-password").addEventListener("click", () => showRecovery(""));
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const button = form.querySelector('button[type="submit"]');
      const messageBox = form.querySelector("#markys-sga-auth-message");
      const email = form.elements.email.value.trim();
      const password = form.elements.password.value;
      button.disabled = true;
      button.textContent = "Verificando...";
      messageBox.textContent = "";
      try {
        const { error } = await client.auth.signInWithPassword({ email, password });
        if (error) throw error;
        await validateSession();
      } catch (error) {
        messageBox.textContent = error.message || "Não foi possível entrar. Confira seus dados.";
      } finally {
        button.disabled = false;
        button.textContent = "Entrar";
      }
    });
  }

  function addLogoutButton() {
    if (document.getElementById("markys-sga-logout")) return;
    const profile = cloud.profile;
    const receptionNav = document.querySelector(".reception-nav");
    const toolbar = receptionNav || document.createElement("nav");
    toolbar.id = receptionNav ? "reception-nav-session-items" : "markys-sga-session-actions";
    toolbar.setAttribute("aria-label", receptionNav ? "Menu principal" : "Ações da sessão");
    if (!receptionNav) {
      toolbar.style.cssText = "position:fixed;right:14px;bottom:14px;z-index:9998;display:flex;align-items:center;justify-content:flex-end;gap:8px;flex-wrap:wrap;max-width:calc(100vw - 28px)";
      document.body.appendChild(toolbar);
    }
    const addMenuIcon = (element, imageUrl, label) => {
      if (!receptionNav) return;
      element.classList.add("reception-nav-btn");
      element.style.cssText = "text-decoration:none;display:flex;align-items:center;gap:9px";
      element.innerHTML = '<img class="reception-nav-icon" src="' + imageUrl + '" alt=""><span>' + label + '</span>';
    };
    if (profile && ["master", "financeiro", "administrador"].includes(profile.role) && !publicMode && !financeMode && !document.getElementById("markys-sga-finance")) {
      const financeButton = document.createElement("a");
      financeButton.id = "markys-sga-finance";
      financeButton.href = "/financeiro.html";
      financeButton.textContent = "Financeiro";
      financeButton.setAttribute("aria-label", "Abrir módulo Financeiro");
      if (receptionNav) {
        addMenuIcon(financeButton, "FINANCEIRO.png", "Financeiro");
      } else {
        financeButton.style.cssText = "position:static;border:0;border-radius:9px;padding:9px 12px;background:#173b73;color:#fff;text-decoration:none;font:700 11px Segoe UI,Arial,sans-serif;box-shadow:0 4px 16px #0002;cursor:pointer;white-space:nowrap";
      }
      toolbar.appendChild(financeButton);
    }
    if (profile && profile.role === "master" && !publicMode && !document.getElementById("markys-sga-admin-logins")) {
      const adminButton = document.createElement("a");
      adminButton.id = "markys-sga-admin-logins";
      adminButton.href = "/admin-logins.html";
      adminButton.textContent = "Administrar logins";
      adminButton.setAttribute("aria-label", "Abrir administração de logins");
      if (receptionNav) {
        addMenuIcon(adminButton, "ADMINISTRAR LOGINS.png", "Administrar Logins");
      } else {
        adminButton.style.cssText = "position:static;border:0;border-radius:9px;padding:9px 12px;background:#087f8c;color:#fff;text-decoration:none;font:700 11px Segoe UI,Arial,sans-serif;box-shadow:0 4px 16px #0002;cursor:pointer;white-space:nowrap";
      }
      toolbar.appendChild(adminButton);
    }
    const button = document.createElement("button");
    button.id = "markys-sga-logout";
    button.type = "button";
    button.textContent = "Sair da conta";
    button.setAttribute("aria-label", "Sair da conta");
    if (receptionNav) {
      addMenuIcon(button, "SAIR DA CONTA.png", "Sair da Conta");
    } else {
      button.style.cssText = "position:static;border:0;border-radius:9px;padding:9px 12px;background:#20313a;color:#fff;font:700 11px Segoe UI,Arial,sans-serif;box-shadow:0 4px 16px #0002;cursor:pointer;white-space:nowrap";
    }
    button.addEventListener("click", async () => {
      button.disabled = true;
      if (!receptionNav) button.textContent = "Saindo...";
      try {
        const { error } = await client.auth.signOut({ scope: "local" });
        if (error) throw error;
        // Always leave the protected module after logout. The reception page
        // is the canonical entry point and will display the login overlay.
        location.replace("/");
      } catch (error) {
        button.disabled = false;
        if (!receptionNav) button.textContent = "Sair da conta";
        alert("Não foi possível encerrar a sessão: " + (error.message || "tente novamente."));
      }
    });
    toolbar.appendChild(button);
  }


  async function renderClinicIdentity(profile) {
    if (publicMode || localMode) return;
    const brandInfo = document.querySelector("header .brand > div");
    if (!brandInfo) return;
    let label = document.getElementById("markys-active-clinic");
    if (!label) {
      label = document.createElement("span");
      label.id = "markys-active-clinic";
      label.style.cssText = "display:block;margin-top:5px;color:#173b73;font-size:11px;font-weight:750;letter-spacing:.25px;line-height:1.3";
      brandInfo.appendChild(label);
    }
    if (!profile || !profile.clinic_id) {
      label.textContent = profile && profile.role === "master" ? "ACESSO MASTER" : "CLÍNICA NÃO IDENTIFICADA";
      return;
    }
    label.textContent = "CLÍNICA: carregando...";
    const { data, error } = await client.from("markys_clinics").select("name").eq("id", profile.clinic_id).maybeSingle();
    label.textContent = !error && data && data.name ? "CLÍNICA: " + data.name : "CLÍNICA NÃO IDENTIFICADA";
  }


  function renderAppFooter() {
    let footer = document.getElementById("markys-app-footer");
    if (!footer) {
      footer = document.createElement("footer");
      footer.id = "markys-app-footer";
      footer.textContent = "Desenvolvido por Daniel Marques";
      document.body.appendChild(footer);
    }
    footer.style.cssText = "display:block;width:100%;margin:22px auto 16px;padding:12px 16px;text-align:center;color:#718096;font:600 11px Segoe UI,Arial,sans-serif;letter-spacing:.25px;border-top:1px solid #dce5e9;background:rgba(255,255,255,.55);text-transform:none";
  }

  async function validateSession() {
    const { data, error } = await client.auth.getUser();
    if (error || !data.user) {
      if (publicMode) showAccessMessage("Abra esta tela pelo botão disponível na recepção e mantenha uma sessão autorizada.");
      else showLogin("");
      return false;
    }
    const { data: profile, error: profileError } = await client
      .from("profiles")
      .select("id, display_name, role, active, clinic_id")
      .eq("id", data.user.id)
      .maybeSingle();
    if (profileError || !profile || !profile.active) {
      await client.auth.signOut();
      showLogin("Conta sem perfil ativo. Solicite ao administrador a liberação do acesso.");
      return false;
    }
    if (financeMode && !["master", "financeiro", "administrador"].includes(profile.role)) {
      showAccessMessage("Acesso restrito ao Master e aos usuários com perfil Financeiro.");
      return false;
    }
    if (professionalMode && !["master", "profissional", "administrador"].includes(profile.role)) {
      showAccessMessage("Acesso restrito aos usuários Profissional, Administrador e Master.");
      return false;
    }
    if (publicMode && !["master", "recepcao", "profissional", "financeiro", "administrador"].includes(profile.role)) {
      showAccessMessage("Abra esta tela pelo botão disponível na recepção. Esta conta não tem permissão para exibir as chamadas.");
      return false;
    }
    if (profile.role === "profissional" && !professionalMode && !publicMode) {
      location.replace("/consultorio.html");
      return false;
    }
    if (overlay) {
      overlay.remove();
      overlay = null;
    }
    cloud.resolveAuth(profile);
    await renderClinicIdentity(profile);
    renderAppFooter();
    // Render session navigation before queue loading so a queue/network error
    // cannot hide Master actions such as Financeiro and Administração de Logins.
    addLogoutButton();
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
    if (!financeMode) {
      try {
        await cloud.readQueue({ publicMode });
      } catch (queueError) {
        console.error("[MARKYS SGA] Falha ao carregar a fila inicial:", queueError);
      }
    }
    return true;
  }

  if (localMode) {
    if (financeMode) {
      showAccessMessage("O módulo Financeiro exige autenticação com perfil Financeiro, Administrador ou Master.");
      return;
    }
    cloud.resolveAuth({ role: "local", active: true });
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
    return;
  }

  // The hallway display is intentionally public and read-only. It uses a
  // separate anonymous Supabase client and never inherits a staff session.
  if (publicMode) {
    cloud.resolveAuth({ role: "public_display", active: true });
    root.classList.remove("markys-sga-auth-checking", "markys-auth-checking");
    return;
  }

  if (authFlow === "invite" || authFlow === "recovery" || authFlow === "signup") {
    showPasswordSetup(authFlow === "invite" ? "Defina sua senha para ativar o acesso." : "Defina sua nova senha.");
    return;
  }

  client.auth.onAuthStateChange((event) => {
    if (event === "SIGNED_OUT") {
      if (location.pathname !== "/") location.replace("/");
      else location.reload();
    }
  });

  validateSession().catch(error => {
    showLogin(error.message || "Não foi possível validar a sessão. Tente novamente.");
  });
})();