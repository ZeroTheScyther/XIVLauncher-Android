using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using XlaBoot.Localization;

namespace XlaBoot.ViewModels;

/// <summary>One saved login in the account list on the login page.</summary>
public sealed partial class SavedAccountRow : ObservableObject
{
    public SavedAccountRow(SavedLogin login, Action<SavedAccountRow> pick, Action<SavedAccountRow> remove)
    {
        Login = login;
        Pick = new RelayCommand(() => pick(this));
        Remove = new RelayCommand(() => remove(this));
    }

    public SavedLogin Login { get; }
    public string User => Login.User;
    public IRelayCommand Pick { get; }
    public IRelayCommand Remove { get; }

    [ObservableProperty]
    private bool _isSelected;
}

/// <summary>
/// Saved accounts, most recently used first. Logging in with "Remember login" adds or refreshes that account;
/// logging in without it forgets only that account. The form starts on the most recent one.
/// </summary>
public partial class MainViewModel
{
    public ObservableCollection<SavedAccountRow> SavedAccounts { get; } = new();

    public bool HasSavedAccounts => SavedAccounts.Count > 0;

    [ObservableProperty]
    private bool _isAccountListOpen;

    /// <summary>The account row's text: the username in the form, or "New account" while it is empty.</summary>
    public string AccountPickerLabel =>
        string.IsNullOrWhiteSpace(Username) ? Strings.Login_NewAccount : Username.Trim();

    partial void OnUsernameChanged(string value)
    {
        OnPropertyChanged(nameof(AccountPickerLabel));
        MarkSelectedAccount();
    }

    [RelayCommand]
    private void ToggleAccountList() => IsAccountListOpen = !IsAccountListOpen;

    [RelayCommand]
    private void AddAccount()
    {
        FillForm(null);
        IsAccountListOpen = false;
    }

    private void LoadSavedAccounts()
    {
        var logins = LoadCredentials?.Invoke() ?? Array.Empty<SavedLogin>();
        ShowAccounts(logins);
        FillForm(logins.FirstOrDefault());
    }

    private void ShowAccounts(IEnumerable<SavedLogin> logins)
    {
        SavedAccounts.Clear();
        foreach (var login in logins)
            SavedAccounts.Add(new SavedAccountRow(login, PickAccount, RemoveAccount));
        MarkSelectedAccount();
        OnPropertyChanged(nameof(HasSavedAccounts));
        if (SavedAccounts.Count == 0)
            IsAccountListOpen = false;
    }

    private void PickAccount(SavedAccountRow row)
    {
        FillForm(row.Login);
        IsAccountListOpen = false;
    }

    private void RemoveAccount(SavedAccountRow row)
    {
        ForgetCredentials?.Invoke(row.User);
        var wasShown = IsSameUser(row.User, Username);
        ShowAccounts(SavedAccounts.Where(r => r != row).Select(r => r.Login).ToList());
        if (wasShown)
            FillForm(null);
    }

    /// <summary>Puts a saved login in the form, or clears it for a new account when null.</summary>
    private void FillForm(SavedLogin? login)
    {
        Username = login?.User ?? "";
        Password = login?.Password ?? "";
        UseOtp = login?.UseOtp ?? false;
        IsSteamAccount = login?.IsSteam ?? false;
        // Older builds kept the free trial box app-wide in the "free_trial" setting; a login saved then has no
        // value of its own, so it takes that one until it is next saved.
        IsFreeTrial = login == null ? false : login.IsFreeTrial ?? AppHost.Get("free_trial", "OFF") == "ON";
        _steamTokens = login is { SteamAccount: { } account, SteamRefreshToken: { } token }
            ? new Steam.SteamTokens(account, token, login.SteamGuardData)
            : null;
        OnPropertyChanged(nameof(SteamStatus));
    }

    /// <summary>After a login Square Enix accepted: keep or forget this account, then refresh the list.</summary>
    private void RememberThisLogin()
    {
        var user = Username.Trim();
        if (RememberLogin)
        {
            var login = new SavedLogin(user, Password, UseOtp, IsSteamAccount,
                _steamTokens?.Account, _steamTokens?.RefreshToken, _steamTokens?.GuardData, IsFreeTrial);
            SaveCredentials?.Invoke(login);
            ShowAccounts(SavedAccounts.Select(r => r.Login).Where(l => !IsSameUser(l.User, user)).Prepend(login).ToList());
        }
        else
        {
            ForgetCredentials?.Invoke(user);
            ShowAccounts(SavedAccounts.Select(r => r.Login).Where(l => !IsSameUser(l.User, user)).ToList());
        }
    }

    private void MarkSelectedAccount()
    {
        foreach (var row in SavedAccounts)
            row.IsSelected = IsSameUser(row.User, Username);
    }

    // Square Enix IDs are not case sensitive.
    public static bool IsSameUser(string a, string b) =>
        string.Equals(a.Trim(), b.Trim(), StringComparison.OrdinalIgnoreCase);
}
