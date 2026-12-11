import { useEffect, useMemo, useState } from 'react'
import {
  ExternalLink,
  LogOut,
  Plus,
  ShieldCheck,
  Trash2,
  UserCog,
  X,
} from 'lucide-react'
import { ADMIN_SESSION_KEY, createAdminClient, isConfigured } from './supabase'
import { DAYS, FREQUENCIES, SPORTS } from './Welcome'

const formatCreatedAt = (value) =>
  new Intl.DateTimeFormat('fr-FR', {
    day: 'numeric',
    month: 'long',
    year: 'numeric',
  }).format(new Date(value))

function rememberAdminEntry() {
  const params = new URLSearchParams(window.location.search)
  if (!params.get('admin')) return sessionStorage.getItem(ADMIN_SESSION_KEY) || ''
  window.history.replaceState({}, '', `${window.location.pathname}?admin`)
  return sessionStorage.getItem(ADMIN_SESSION_KEY) || ''
}

export default function Admin() {
  const [adminToken, setAdminToken] = useState(rememberAdminEntry)
  const [login, setLogin] = useState('')
  const [password, setPassword] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const client = useMemo(() => createAdminClient(adminToken), [adminToken])
  const [groups, setGroups] = useState([])
  const [groupAdmins, setGroupAdmins] = useState([])
  const [scopedGroupId, setScopedGroupId] = useState('')
  const [adminForm, setAdminForm] = useState(null)
  const [adminBusy, setAdminBusy] = useState(false)
  const [removingAdminId, setRemovingAdminId] = useState('')
  const [loading, setLoading] = useState(Boolean(adminToken) && isConfigured)
  const [authorized, setAuthorized] = useState(false)
  const [error, setError] = useState('')
  const [deletingId, setDeletingId] = useState('')

  const isSuperAdmin = authorized && !scopedGroupId

  useEffect(() => {
    if (!isConfigured || !adminToken) {
      setAuthorized(false)
      setLoading(false)
      return undefined
    }

    let cancelled = false
    async function loadGroups() {
      const { data: isAdmin, error: authError } =
        await client.rpc('request_is_admin')
      if (cancelled) return
      if (authError || !isAdmin) {
        sessionStorage.removeItem(ADMIN_SESSION_KEY)
        setAdminToken('')
        setAuthorized(false)
        setError('')
        setLoading(false)
        return
      }

      setAuthorized(true)
      const [groupsResult, adminsResult, scopeResult] = await Promise.all([
        client
          .from('groups')
          .select('*')
          .order('created_at', { ascending: false }),
        client.rpc('list_group_admins'),
        client.rpc('request_admin_group_id'),
      ])

      if (cancelled) return
      if (groupsResult.error) setError(groupsResult.error.message)
      else setGroups(groupsResult.data || [])
      setGroupAdmins(adminsResult.error ? [] : adminsResult.data || [])
      setScopedGroupId(scopeResult.error ? '' : scopeResult.data || '')
      setLoading(false)
    }

    loadGroups()
    return () => {
      cancelled = true
    }
  }, [adminToken, client])

  async function signIn(event) {
    event.preventDefault()
    setSubmitting(true)
    setError('')
    const { data, error: loginError } = await createAdminClient().rpc(
      'admin_login',
      { p_login: login.trim(), p_password: password },
    )
    if (loginError) setError(loginError.message)
    else if (!data) setError('Identifiant ou mot de passe incorrect.')
    else {
      sessionStorage.setItem(ADMIN_SESSION_KEY, data)
      setPassword('')
      setLoading(true)
      setAdminToken(data)
    }
    setSubmitting(false)
  }

  function signOut() {
    sessionStorage.removeItem(ADMIN_SESSION_KEY)
    setAdminToken('')
    setAuthorized(false)
    setGroups([])
    setGroupAdmins([])
    setScopedGroupId('')
    setPassword('')
    window.location.assign('/')
  }

  async function deleteGroup(group) {
    const confirmed = window.confirm(
      `Supprimer définitivement le groupe « ${group.name} », ses joueurs et tout son planning ?`,
    )
    if (!confirmed) return

    setDeletingId(group.id)
    setError('')
    const { error: deleteError } = await client
      .from('groups')
      .delete()
      .eq('id', group.id)

    if (deleteError) setError(deleteError.message)
    else {
      setGroups((current) => current.filter((item) => item.id !== group.id))
      setGroupAdmins((current) =>
        current.filter((item) => item.group_id !== group.id),
      )
    }
    setDeletingId('')
  }

  async function createGroupAdmin(group) {
    if (
      !adminForm ||
      !adminForm.login.trim() ||
      adminForm.password.length < 8
    ) {
      setError(
        'Indiquez un identifiant et un mot de passe de 8 caractères minimum.',
      )
      return
    }
    setAdminBusy(true)
    setError('')
    const { error: createError } = await client.rpc('create_group_admin', {
      p_group_id: group.id,
      p_login: adminForm.login.trim(),
      p_password: adminForm.password,
    })
    if (createError) setError(createError.message)
    else {
      setAdminForm(null)
      const { data } = await client.rpc('list_group_admins')
      if (data) setGroupAdmins(data)
    }
    setAdminBusy(false)
  }

  async function removeGroupAdmin(admin) {
    const confirmed = window.confirm(
      `Retirer l'accès administrateur « ${admin.login} » pour le groupe « ${admin.group_name} » ?`,
    )
    if (!confirmed) return

    setRemovingAdminId(admin.id)
    setError('')
    const { error: deleteError } = await client.rpc('delete_group_admin', {
      p_admin_id: admin.id,
    })
    if (deleteError) setError(deleteError.message)
    else
      setGroupAdmins((current) =>
        current.filter((item) => item.id !== admin.id),
      )
    setRemovingAdminId('')
  }

  if (!isConfigured) {
    return (
      <main className="link-state">
        <span className="admin-mark"><ShieldCheck size={28} /></span>
        <h1>Administration</h1>
        <p>L’espace administrateur nécessite Supabase.</p>
        <a href="/">Retour à l’accueil</a>
      </main>
    )
  }

  if (loading) {
    return <main className="link-state"><h1>Ouverture de l’administration…</h1></main>
  }

  if (!authorized) {
    return (
      <main className="admin-page">
        <header className="admin-header">
          <div className="brand">
            <span className="admin-mark"><ShieldCheck size={20} /></span>
            <span>Administration</span>
          </div>
          <a className="icon-button" href="/">
            <LogOut size={17} /> Quitter
          </a>
        </header>
        <section className="admin-content">
          <form className="admin-login" onSubmit={signIn}>
            <div>
              <p className="eyebrow">Accès réservé</p>
              <h1>Connexion</h1>
            </div>
            <p>
              L’identifiant et le mot de passe sont demandés avant d’afficher
              ou de supprimer les groupes.
            </p>
            {error && <div className="form-error">{error}</div>}
            <label>
              Identifiant
              <input
                required
                autoComplete="username"
                value={login}
                onChange={(event) => setLogin(event.target.value)}
              />
            </label>
            <label>
              Mot de passe
              <input
                required
                type="password"
                autoComplete="current-password"
                value={password}
                onChange={(event) => setPassword(event.target.value)}
              />
            </label>
            <button className="create-group-button" disabled={submitting}>
              {submitting ? 'Connexion…' : 'Se connecter'}
            </button>
          </form>
        </section>
      </main>
    )
  }

  return (
    <main className="admin-page">
      <header className="admin-header">
        <div className="brand">
          <span className="admin-mark"><ShieldCheck size={20} /></span>
          <span>Administration</span>
        </div>
        <button className="icon-button" onClick={signOut}>
          <LogOut size={17} /> Se déconnecter
        </button>
      </header>

      <section className="admin-content">
        <div className="admin-title">
          <div>
            <p className="eyebrow">
              {isSuperAdmin ? 'Super-administrateur' : 'Administrateur de groupe'}
            </p>
            <h1>{isSuperAdmin ? 'Tous les groupes' : 'Votre groupe'}</h1>
          </div>
          <span className="group-count">
            {groups.length} groupe{groups.length > 1 ? 's' : ''}
          </span>
        </div>

        {!isSuperAdmin && (
          <p className="admin-scope-note">
            Vous n’avez accès qu’au groupe dont vous êtes l’administrateur.
          </p>
        )}

        {error && <div className="error-message">{error}</div>}

        {groups.length === 0 ? (
          <div className="empty-state">
            {isSuperAdmin
              ? 'Aucun groupe n’a encore été créé.'
              : 'Votre groupe est introuvable ou a été supprimé.'}
          </div>
        ) : (
          <div className="admin-group-grid">
            {groups.map((group) => {
              const groupAdminList = groupAdmins.filter(
                (admin) => admin.group_id === group.id,
              )
              return (
                <article className="admin-group-card" key={group.id}>
                  <div className="admin-group-top">
                    <span className="avatar">
                      {group.name.slice(0, 1).toUpperCase()}
                    </span>
                    <small>Créé le {formatCreatedAt(group.created_at)}</small>
                  </div>
                  <h2>{group.name}</h2>
                  <p>{group.hero_message}</p>
                  <div className="admin-group-meta">
                    <span className={`sport-tag sport-${group.sport || 'pelote'}`}>
                      {SPORTS.find(
                        (sport) => sport.value === (group.sport || 'pelote'),
                      )?.label}
                    </span>
                    {group.recurring === false ? (
                      <span>Créneaux à la demande</span>
                    ) : (
                      <>
                        <span>{DAYS[group.meeting_day]}</span>
                        <span>
                          {group.meeting_time.slice(0, 5).replace(':', 'h')}
                        </span>
                        <span>
                          {FREQUENCIES.find(
                            (frequency) =>
                              frequency.value === (group.frequency_weeks || 1),
                          )?.label}
                        </span>
                      </>
                    )}
                  </div>
                  <div
                    className={`admin-card-actions${isSuperAdmin ? '' : ' single'}`}
                  >
                    <a
                      className="open-group-button"
                      href={`/?group=${group.id}&key=${group.access_token}&admin=${encodeURIComponent(adminToken)}`}
                    >
                      Ouvrir <ExternalLink size={16} />
                    </a>
                    {isSuperAdmin && (
                      <button
                        className="delete-group-button"
                        onClick={() => deleteGroup(group)}
                        disabled={deletingId === group.id}
                        title={`Supprimer ${group.name}`}
                        aria-label={`Supprimer ${group.name}`}
                      >
                        <Trash2 size={17} />
                      </button>
                    )}
                  </div>
                  {isSuperAdmin && (
                    <div className="group-admins">
                      <div className="group-admins-title">
                        <UserCog size={14} /> Admin du groupe
                      </div>
                      {groupAdminList.map((admin) => (
                        <div className="group-admin-row" key={admin.id}>
                          <span>{admin.login}</span>
                          <button
                            type="button"
                            onClick={() => removeGroupAdmin(admin)}
                            disabled={removingAdminId === admin.id}
                            aria-label={`Retirer l'accès de ${admin.login}`}
                          >
                            <X size={13} />
                          </button>
                        </div>
                      ))}
                      {adminForm?.groupId === group.id ? (
                        <form
                          className="group-admin-form"
                          onSubmit={(event) => {
                            event.preventDefault()
                            createGroupAdmin(group)
                          }}
                        >
                          <input
                            required
                            maxLength={40}
                            placeholder="Identifiant"
                            value={adminForm.login}
                            onChange={(event) =>
                              setAdminForm((current) => ({
                                ...current,
                                login: event.target.value,
                              }))
                            }
                          />
                          <input
                            required
                            type="password"
                            placeholder="Mot de passe (8 caractères min.)"
                            value={adminForm.password}
                            onChange={(event) =>
                              setAdminForm((current) => ({
                                ...current,
                                password: event.target.value,
                              }))
                            }
                          />
                          <div className="group-admin-form-actions">
                            <button type="submit" disabled={adminBusy}>
                              {adminBusy ? 'Création…' : 'Créer l’accès'}
                            </button>
                            <button
                              type="button"
                              onClick={() => setAdminForm(null)}
                            >
                              Annuler
                            </button>
                          </div>
                        </form>
                      ) : (
                        <button
                          type="button"
                          className="group-admin-add"
                          onClick={() =>
                            setAdminForm({
                              groupId: group.id,
                              login: '',
                              password: '',
                            })
                          }
                        >
                          <Plus size={13} /> Nommer un administrateur
                        </button>
                      )}
                    </div>
                  )}
                </article>
              )
            })}
          </div>
        )}
      </section>
    </main>
  )
}
