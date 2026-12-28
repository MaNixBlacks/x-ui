import { useCallback, useEffect, useId, useMemo, useRef, useState } from 'react';
import { useTranslation } from 'react-i18next';
import {
  Button,
  Checkbox,
  Form,
  Input,
  Modal,
  Popconfirm,
  Select,
  Space,
  Tag,
  Tooltip,
  message,
} from 'antd';
import {
  DeleteOutlined,
  DownloadOutlined,
  StopOutlined,
  SyncOutlined,
  UnlockOutlined,
} from '@ant-design/icons';

import { FileManager, HttpUtil, IntlUtil, PromiseUtil } from '@/utils';
import { activateOnKey } from '@/utils/a11y';
import { useDatepicker } from '@/hooks/useDatepicker';
import { useMediaQuery } from '@/hooks/useMediaQuery';
import './log-viewer.css';
import './XrayLogModal.css';

interface TorrentBlockModalProps {
  open: boolean;
  onClose: () => void;
}

export interface TorrentBlockItem {
  id: number;
  email: string;
  sourceIp: string;
  target: string;
  protocol: string;
  reason: string;
  blockedAt: number;
  unblockAt: number;
  durationSec: number;
  active: boolean;
  remainingSec: number;
  unblockedEarly: boolean;
}

export interface TorrentBlockListResponse {
  enabled: boolean;
  mode: string;
  durationSec: number;
  fanoutEnabled: boolean;
  whitelist: string;
  activeCount: number;
  totalStored: number;
  blocks: TorrentBlockItem[];
}

const AUTO_UPDATE_INTERVAL = 5000;

function formatRemaining(sec: number): string {
  const s = Math.max(0, Math.floor(sec));
  const m = Math.floor(s / 60);
  const r = s % 60;
  return `${m}:${String(r).padStart(2, '0')}`;
}

function protocolTagColor(proto: string): string {
  switch (proto) {
    case 'bittorrent-tcp':
    case 'bittorrent-utp-handshake':
      return 'red';
    case 'bittorrent-dht':
    case 'bittorrent-udp-tracker':
    case 'bittorrent-http-tracker':
      return 'volcano';
    case 'bittorrent-utp':
    case 'bittorrent-lsd':
      return 'orange';
    case 'bittorrent-fanout':
      return 'magenta';
    default:
      return 'default';
  }
}

export default function TorrentBlockModal({ open, onClose }: TorrentBlockModalProps) {
  const { t } = useTranslation();
  const uid = useId();
  const { datepicker } = useDatepicker();
  const { isMobile } = useMediaQuery();
  const [messageApi, contextHolder] = message.useMessage();

  const [limit, setLimit] = useState('50');
  const [filter, setFilter] = useState('');
  const [autoUpdate, setAutoUpdate] = useState(false);
  const [loading, setLoading] = useState(false);
  const [unblockingEmail, setUnblockingEmail] = useState<string | null>(null);
  const [clearing, setClearing] = useState(false);
  const [data, setData] = useState<TorrentBlockListResponse | null>(null);
  const [nowSec, setNowSec] = useState(() => Math.floor(Date.now() / 1000));

  const loadBlocks = useCallback(async (): Promise<TorrentBlockListResponse | null> => {
    const msg = await HttpUtil.post<TorrentBlockListResponse>('/panel/api/server/torrentBlocks', {
      limit: Number(limit) || 50,
      filter,
    });
    return msg?.success && msg.obj ? msg.obj : null;
  }, [limit, filter]);

  const refresh = useCallback(async () => {
    setLoading(true);
    try {
      const next = await loadBlocks();
      if (next) {
        setData(next);
        setNowSec(Math.floor(Date.now() / 1000));
      }
      await PromiseUtil.sleep(200);
    } finally {
      setLoading(false);
    }
  }, [loadBlocks]);

  const refreshRef = useRef(refresh);
  useEffect(() => {
    refreshRef.current = refresh;
  });

  const refreshKey = open ? limit : null;
  const [loadingKey, setLoadingKey] = useState<string | null>(null);
  if (refreshKey !== loadingKey) {
    setLoadingKey(refreshKey);
    if (refreshKey) setLoading(true);
  }

  useEffect(() => {
    if (!open) return;
    let superseded = false;
    void (async () => {
      try {
        const next = await loadBlocks();
        if (superseded) return;
        if (next) {
          setData(next);
          setNowSec(Math.floor(Date.now() / 1000));
        }
      } finally {
        if (!superseded) setLoading(false);
      }
    })();
    return () => {
      superseded = true;
    };
  }, [open, loadBlocks]);

  useEffect(() => {
    if (!open || !autoUpdate) return;
    const id = setInterval(() => {
      void refreshRef.current();
    }, AUTO_UPDATE_INTERVAL);
    return () => clearInterval(id);
  }, [open, autoUpdate]);

  const blocks = useMemo(() => data?.blocks ?? [], [data]);
  const hasActive = useMemo(
    () => blocks.some((b) => b.active && b.unblockAt > nowSec),
    [blocks, nowSec],
  );

  useEffect(() => {
    if (!open || !hasActive) return;
    const id = setInterval(() => {
      setNowSec(Math.floor(Date.now() / 1000));
    }, 1000);
    return () => clearInterval(id);
  }, [open, hasActive]);

  const liveActiveCount = useMemo(() => {
    if (!data) return 0;
    if (filter.trim() !== '') return data.activeCount;
    const liveEmails = new Set<string>();
    for (const b of blocks) {
      if (b.active && !b.unblockedEarly && b.unblockAt > nowSec) {
        liveEmails.add(b.email.toLowerCase());
      }
    }
    return liveEmails.size > 0 ? Math.max(liveEmails.size, data.activeCount) : 0;
  }, [data, blocks, nowSec, filter]);

  function formatUnix(sec?: number): string {
    if (!sec) return '—';
    return IntlUtil.formatDate(sec * 1000, datepicker);
  }

  async function handleUnblock(email: string) {
    setUnblockingEmail(email);
    try {
      const msg = await HttpUtil.post('/panel/api/server/torrentBlocks/unblock', { email });
      if (msg?.success) {
        messageApi.success(t('pages.index.torrentUnblockSuccess', { email }));
        await refresh();
      }
    } finally {
      setUnblockingEmail(null);
    }
  }

  async function handleClear() {
    setClearing(true);
    try {
      const msg = await HttpUtil.post('/panel/api/server/torrentBlocks/clear');
      if (msg?.success) {
        messageApi.success(t('pages.index.torrentClearSuccess'));
        await refresh();
      }
    } finally {
      setClearing(false);
    }
  }

  function downloadJSON() {
    const payload = JSON.stringify(data ?? { blocks: [] }, null, 2);
    FileManager.downloadTextFile(payload, 'torrent-blocks.json');
  }

  const modeLabel = useMemo(() => {
    switch (data?.mode) {
      case 'on':
        return t('pages.settings.torrentBlockerModeOn');
      case 'auto':
        return t('pages.settings.torrentBlockerModeAuto');
      default:
        return t('pages.settings.torrentBlockerModeOff');
    }
  }, [data?.mode, t]);

  return (
    <Modal
      open={open}
      footer={null}
      width={isMobile ? '100vw' : '82vw'}
      style={isMobile ? { top: 0, paddingBottom: 0, maxWidth: '100vw' } : undefined}
      className={isMobile ? 'xraylog-modal-mobile' : undefined}
      onCancel={onClose}
      title={
        <Space size={8} wrap>
          <StopOutlined aria-hidden />
          <span>{t('pages.index.torrentBlocks')}</span>
          {data && (
            <>
              <Tag color={data.enabled ? 'green' : 'default'}>
                {data.enabled
                  ? `${t('pages.index.torrentBlockerEnabled')} (${modeLabel} · ${data.durationSec}s)`
                  : `${t('pages.index.torrentBlockerDisabled')} (${modeLabel})`}
              </Tag>
              {liveActiveCount > 0 && (
                <Tag color="red">
                  {t('pages.index.torrentActiveBans', { count: liveActiveCount })}
                </Tag>
              )}
              {data.fanoutEnabled && <Tag color="orange">MSE/PE Fanout</Tag>}
            </>
          )}
          <SyncOutlined
            spin={loading}
            className="reload-icon"
            role="button"
            tabIndex={0}
            aria-label={t('refresh')}
            onClick={() => void refresh()}
            onKeyDown={activateOnKey(() => void refresh())}
          />
        </Space>
      }
    >
      {contextHolder}
      <Form layout="inline" className="log-toolbar">
        <Form.Item>
          <Select
            aria-label={t('pages.index.logLines')}
            value={limit}
            size="small"
            style={{ width: 90 }}
            onChange={setLimit}
            options={[
              { value: '50', label: '50' },
              { value: '100', label: '100' },
              { value: '200', label: '200' },
            ]}
          />
        </Form.Item>
        <Form.Item htmlFor={`${uid}-filter`} label={t('filter')} className="filter-item">
          <Input
            id={`${uid}-filter`}
            value={filter}
            size="small"
            placeholder={t('pages.index.torrentFilterPlaceholder')}
            onChange={(e) => setFilter(e.target.value)}
            onKeyUp={(e) => {
              if (e.key === 'Enter') void refresh();
            }}
          />
        </Form.Item>
        <Form.Item>
          <Checkbox checked={autoUpdate} onChange={(e) => setAutoUpdate(e.target.checked)}>
            {t('pages.index.autoUpdate')}
          </Checkbox>
        </Form.Item>
        <Form.Item className="download-item">
          <Space size={6}>
            <Popconfirm
              title={t('pages.index.torrentClearConfirm')}
              okText={t('confirm')}
              cancelText={t('cancel')}
              onConfirm={() => void handleClear()}
            >
              <Tooltip title={t('pages.index.torrentClear')}>
                <Button
                  size="small"
                  danger
                  loading={clearing}
                  icon={<DeleteOutlined aria-hidden />}
                  aria-label={t('pages.index.torrentClear')}
                />
              </Tooltip>
            </Popconfirm>
            <Tooltip title={t('download')}>
              <Button
                type="primary"
                size="small"
                onClick={downloadJSON}
                icon={<DownloadOutlined aria-hidden />}
                aria-label={t('download')}
              />
            </Tooltip>
          </Space>
        </Form.Item>
      </Form>

      <div className={`log-container ${isMobile ? 'log-container-mobile' : ''}`}>
        {blocks.length === 0 ? (
          <div className="log-empty">{t('pages.index.torrentNoRecords')}</div>
        ) : isMobile ? (
          blocks.map((item) => {
            const isLive = item.active && !item.unblockedEarly && item.unblockAt > nowSec;
            const rem = isLive ? Math.max(0, item.unblockAt - nowSec) : 0;
            return (
              <div key={`${item.id}-${item.blockedAt}`} className="log-card">
                <div className="log-card-head">
                  <span className="log-time">{formatUnix(item.blockedAt)}</span>
                  <Space size={4}>
                    {isLive ? (
                      <Tag color="red" className="log-event-tag">
                        {`${t('pages.index.torrentStatusActive')} · ${formatRemaining(rem)}`}
                      </Tag>
                    ) : item.unblockedEarly ? (
                      <Tag color="gold" className="log-event-tag">
                        {t('pages.index.torrentStatusUnblockedEarly')}
                      </Tag>
                    ) : (
                      <Tag className="log-event-tag">{t('pages.index.torrentStatusExpired')}</Tag>
                    )}
                    <Tag color={protocolTagColor(item.protocol)} className="log-event-tag">
                      {item.protocol}
                    </Tag>
                  </Space>
                </div>
                <div className="log-route">
                  <b>{item.email}</b>
                  <span className="log-arrow">·</span>
                  <span>{item.reason}</span>
                </div>
                <div className="log-meta">
                  {item.sourceIp && (
                    <span className="log-meta-pair">
                      <span className="log-meta-key">IP</span>
                      <span className="log-meta-val">{item.sourceIp}</span>
                    </span>
                  )}
                  {item.target && (
                    <span className="log-meta-pair">
                      <span className="log-meta-key">TO</span>
                      <span className="log-meta-val">{item.target}</span>
                    </span>
                  )}
                  {isLive && (
                    <Button
                      size="small"
                      type="link"
                      icon={<UnlockOutlined aria-hidden />}
                      loading={unblockingEmail === item.email}
                      onClick={() => void handleUnblock(item.email)}
                    >
                      {t('pages.index.torrentUnblock')}
                    </Button>
                  )}
                </div>
              </div>
            );
          })
        ) : (
          <table className="xraylog-table">
            <thead>
              <tr>
                <th>{t('pages.index.torrentColBlockedAt')}</th>
                <th>{t('pages.index.torrentColStatus')}</th>
                <th>{t('pages.index.torrentColUser')}</th>
                <th>{t('pages.index.torrentColReason')}</th>
                <th>{t('pages.index.torrentColSourceIp')}</th>
                <th>{t('pages.index.torrentColTarget')}</th>
                <th>{t('pages.index.torrentColAction')}</th>
              </tr>
            </thead>
            <tbody>
              {blocks.map((item) => {
                const isLive = item.active && !item.unblockedEarly && item.unblockAt > nowSec;
                const rem = isLive ? Math.max(0, item.unblockAt - nowSec) : 0;
                return (
                  <tr key={`${item.id}-${item.blockedAt}`} className={isLive ? 'log-row-1' : ''}>
                    <td>
                      <b>{formatUnix(item.blockedAt)}</b>
                    </td>
                    <td>
                      {isLive ? (
                        <Tag color="red">
                          {`${t('pages.index.torrentStatusActive')} (${formatRemaining(rem)})`}
                        </Tag>
                      ) : item.unblockedEarly ? (
                        <Tag color="gold">{t('pages.index.torrentStatusUnblockedEarly')}</Tag>
                      ) : (
                        <Tag>{t('pages.index.torrentStatusExpired')}</Tag>
                      )}
                    </td>
                    <td>
                      <b>{item.email}</b>
                    </td>
                    <td>
                      <Tag color={protocolTagColor(item.protocol)}>{item.protocol}</Tag>
                      {item.reason}
                    </td>
                    <td>{item.sourceIp || '—'}</td>
                    <td>{item.target || '—'}</td>
                    <td>
                      {isLive ? (
                        <Button
                          size="small"
                          type="link"
                          icon={<UnlockOutlined aria-hidden />}
                          loading={unblockingEmail === item.email}
                          onClick={() => void handleUnblock(item.email)}
                        >
                          {t('pages.index.torrentUnblock')}
                        </Button>
                      ) : (
                        <span style={{ opacity: 0.5 }}>{formatUnix(item.unblockAt)}</span>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>
    </Modal>
  );
}
