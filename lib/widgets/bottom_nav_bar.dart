import 'package:flutter/material.dart';

/// Bottom tab bar with "Scan" and "Library" tabs.
///
/// Height adapts to the device's bottom safe-area inset (home indicator on
/// iPhones, gesture bar on Android) so it never gets covered.
class BottomNavBar extends StatelessWidget {
  final String activeTab; // 'scan' or 'library'
  final ValueChanged<String> onChanged;

  const BottomNavBar({
    super.key,
    required this.activeTab,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return Container(
      padding: EdgeInsets.only(top: 10, bottom: bottomInset + 10),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(
          top: BorderSide(color: Color(0x14000000), width: 1),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _NavItem(
            label: 'Scan',
            icon: Icons.grid_view_rounded,
            isActive: activeTab == 'scan',
            onTap: () => onChanged('scan'),
          ),
          _NavItem(
            label: 'Library',
            icon: Icons.view_agenda_outlined,
            isActive: activeTab == 'library',
            onTap: () => onChanged('library'),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isActive;
  final VoidCallback onTap;

  const _NavItem({
    required this.label,
    required this.icon,
    required this.isActive,
    required this.onTap,
  });

  static const _activeColor = Color(0xFF15803D); // matches capture button green
  static const _inactiveColor = Color(0xFF9CA3AF);

  @override
  Widget build(BuildContext context) {
    final color = isActive ? _activeColor : _inactiveColor;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}