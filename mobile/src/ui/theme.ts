/** Bảng màu / chữ / khoảng cách cho giao diện tiếp cận.
 *
 *  Ba nguyên tắc:
 *   1. Tương phản >= 7:1 (WCAG AAA) vì người giảm thị lực còn sót lại ít thị lực.
 *   2. Mức nguy hiểm phân biệt bằng **màu + hình + chữ**, không chỉ màu (mù màu).
 *   3. Không có phần tử chạm nào nhỏ hơn 64 dp.
 */
import { Tier, Zone } from '../types';

export const colors = {
  bg: '#0B1220',
  bgElevated: '#151F33',
  bgInput: '#1D2A44',
  fg: '#F7FAFF',
  fgMuted: '#A9BAD4',
  border: '#2C3B57',

  info: '#4DC3FF',
  warning: '#FFC93C',
  critical: '#FF5C5C',
  ok: '#4ADE80',
  offline: '#FF8A5C',

  touchPrimary: '#123A63',
  touchDanger: '#5C1A1A',
} as const;

/** Cỡ chữ lớn - người dùng thường tăng font hệ thống, app không được "ăn" thêm. */
export const text = {
  hero: 34,
  title: 26,
  body: 20,
  label: 18,
  small: 16,
} as const;

export const space = { xs: 6, s: 10, m: 16, l: 22, xl: 30 } as const;

export const touch = { min: 64, big: 84 } as const;

export const radius = 18;

export function tierColor(tier: Tier): string {
  switch (tier) {
    case 'critical': return colors.critical;
    case 'warning': return colors.warning;
    case 'info': return colors.info;
    default: return colors.fgMuted;
  }
}

/** Ký tự phân biệt mức độ cho người nhìn được một phần. */
export function tierGlyph(tier: Tier): string {
  switch (tier) {
    case 'critical': return '⛔';
    case 'warning': return '⚠️';
    case 'info': return 'ℹ️';
    default: return '·';
  }
}

export function tierLabelVi(tier: Tier): string {
  switch (tier) {
    case 'critical': return 'Nguy cấp - dừng lại';
    case 'warning': return 'Cẩn thận';
    case 'info': return 'Thông tin';
    default: return 'An toàn';
  }
}

/** Mũi tên hướng - dùng cả cho TalkBack (accessibilityLabel nói lại bằng lời). */
export function zoneGlyph(zone: Zone): string {
  return zone === 'left' ? '◀' : zone === 'right' ? '▶' : '▲';
}

export function zoneLabelVi(zone: Zone): string {
  return zone === 'left' ? 'bên trái' : zone === 'right' ? 'bên phải' : 'chính giữa';
}

export function bandLabelVi(band: string): string {
  switch (band) {
    case 'near': return 'rất gần';
    case 'mid': return 'cách hai bước';
    case 'far': return 'phía xa';
    default: return '';
  }
}

export function formatMeters(m: number): string {
  return `${m.toFixed(1)} m`;
}
