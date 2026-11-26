// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Windows.Controls;
using System.Windows.Input;

namespace Cicada.App;

/// The sign-in steps both the setup card and Settings show: the email, Send code, then the 6-digit
/// code. Holds the fields and what the last try said across re-renders; each window draws it its own way.
sealed class SignInForm
{
    readonly Controller app;
    readonly Action render;
    public readonly TextBox Email = new(), Code = new();
    public bool CodeSent { get; private set; }
    public bool Busy { get; private set; }
    /// What the last try said ("That code didn't work…"), or where the code went.
    public string? Note { get; private set; }

    public SignInForm(Controller app, Action render)
    {
        this.app = app;
        this.render = render;
        Email.KeyDown += (_, e) => { if (e.Key == Key.Enter) _ = Send(); };
        Code.KeyDown += (_, e) => { if (e.Key == Key.Enter) _ = Verify(); };
        // Six digits typed or pasted: no need to press anything.
        Code.TextChanged += (_, _) => { if (!Busy && Digits.Length == 6) _ = Verify(); };
        Code.MaxLength = 12;
        // An email and six digits never need an IME, and a box re-rendered mid-composition takes
        // WPF down (CompositionAdorner fail-fast, seen with the Chinese IME in the test VM).
        InputMethod.SetIsInputMethodEnabled(Email, false);
        InputMethod.SetIsInputMethodEnabled(Code, false);
        System.Windows.Automation.AutomationProperties.SetName(Email, "Email");
        System.Windows.Automation.AutomationProperties.SetName(Code, "6-digit code");
    }

    /// The boxes move to a new frame on every render: let go of them first.
    void Settle() { if (Email.IsKeyboardFocusWithin || Code.IsKeyboardFocusWithin) Keyboard.ClearFocus(); }

    string Digits => new(Code.Text.Where(char.IsAsciiDigit).ToArray());

    public string Action => Busy ? (CodeSent ? "Checking…" : "Sending…") : CodeSent ? "Sign in" : "Send code";

    public Task Go() => CodeSent ? Verify() : Send();

    public async Task Send()
    {
        var email = Email.Text.Trim();
        if (Busy || email.Length == 0) return;
        if (!email.Contains('@')) { Note = SnartAccount.Say(SnartAccount.Result.BadEmail); render(); return; }
        Settle();
        Busy = true; Note = null; render();
        var r = await app.SendCode(email);
        Busy = false;
        if (r == SnartAccount.Result.Sent)
        {
            CodeSent = true;
            Note = $"We sent a 6-digit code to {email}.";
            render();
            _ = Code.Dispatcher.BeginInvoke(() => Code.Focus());
            return;
        }
        Note = SnartAccount.Say(r);
        render();
    }

    public async Task Verify()
    {
        if (Busy) return;
        if (Digits.Length != 6) { Note = "Enter the 6 digits from the email."; render(); return; }
        Settle();
        Busy = true; Note = null; render();
        var r = await app.SignIn(Email.Text, Digits);
        Busy = false;
        if (r == SnartAccount.Result.SignedIn) { CodeSent = false; Code.Clear(); Note = null; }
        else Note = SnartAccount.Say(r);
        render();
    }

    /// "Use another email".
    public void Back()
    {
        Settle();
        CodeSent = false; Code.Clear(); Note = null;
        render();
        _ = Email.Dispatcher.BeginInvoke(() => Email.Focus());
    }
}
