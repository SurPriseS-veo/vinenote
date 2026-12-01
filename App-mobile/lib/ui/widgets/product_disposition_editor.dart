import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/vine_item.dart';
import '../../core/services/items_service.dart';
import 'icon_text.dart';

class ProductDispositionEditor extends StatefulWidget {
  final VineItem item;

  const ProductDispositionEditor({
    super.key,
    required this.item,
  });

  @override
  State<ProductDispositionEditor> createState() => _ProductDispositionEditorState();
}

class _ProductDispositionEditorState extends State<ProductDispositionEditor> {
  final ItemsService _itemsService = ItemsService();

  late ProductDisposition _selectedDisposition;
  late TextEditingController _priceController;
  late TextEditingController _platformController;
  late TextEditingController _recipientController;
  late DateTime _selectedDate;
  late String _selectedPlatform;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _initValues();
  }

  @override
  void didUpdateWidget(covariant ProductDispositionEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.disposition != widget.item.disposition ||
        oldWidget.item.resalePrice != widget.item.resalePrice ||
        oldWidget.item.resalePlatform != widget.item.resalePlatform) {
      _priceController.dispose();
      _platformController.dispose();
      _recipientController.dispose();
      _initValues();
    }
  }

  void _initValues() {
    _selectedDisposition = widget.item.disposition;
    _priceController = TextEditingController(
      text: widget.item.resalePrice != null ? widget.item.resalePrice!.toStringAsFixed(2).replaceAll('.00', '') : '',
    );
    _selectedPlatform = widget.item.resalePlatform.isNotEmpty ? widget.item.resalePlatform : 'Vinted';
    _platformController = TextEditingController(text: widget.item.resalePlatform);
    _recipientController = TextEditingController(text: widget.item.dispositionRecipient);
    _selectedDate = widget.item.dispositionDate ?? DateTime.now();
  }

  @override
  void dispose() {
    _priceController.dispose();
    _platformController.dispose();
    _recipientController.dispose();
    super.dispose();
  }

  Future<void> _selectDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 30)),
      builder: (context, child) {
        return Theme(
          data: ThemeData.dark().copyWith(
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFF8B5CF6),
              onPrimary: Colors.white,
              surface: Color(0xFF1E293B),
              onSurface: Colors.white,
            ),
            dialogTheme: const DialogThemeData(
              backgroundColor: Color(0xFF0F172A),
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _saveDisposition() async {
    setState(() => _isSaving = true);
    try {
      double? price;
      if (_selectedDisposition == ProductDisposition.sold) {
        final raw = _priceController.text.replaceAll(',', '.').replaceAll('€', '').trim();
        price = double.tryParse(raw);
        if (price == null || !price.isFinite || price < 0 || price > 1000000) throw ArgumentError('Prix de vente invalide.');
      }

      final platform = _selectedPlatform == 'Autre'
          ? _platformController.text.trim()
          : _selectedPlatform;

      await _itemsService.updateItemDisposition(
        asin: widget.item.id,
        disposition: _selectedDisposition,
        resalePrice: price,
        resalePlatform: platform,
        dispositionDate: _selectedDate,
        recipient: _recipientController.text.trim(),
      );

      if (mounted) {
        String msg = "Statut du produit mis à jour.";
        if (_selectedDisposition == ProductDisposition.sold) {
          msg = "Vente enregistrée avec succès !";
        } else if (_selectedDisposition == ProductDisposition.donated) {
          msg = "Don enregistré avec succès !";
        } else {
          msg = "Produit remis en \"Conservé\".";
        }

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: _selectedDisposition == ProductDisposition.sold
                ? const Color(0xFF8B5CF6)
                : (_selectedDisposition == ProductDisposition.donated
                    ? const Color(0xFFEC4899)
                    : const Color(0xFF10B981)),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Erreur lors de la sauvegarde : $e"),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSaving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateFormat = DateFormat('dd/MM/yyyy');

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _selectedDisposition == ProductDisposition.sold
              ? const Color(0xFF8B5CF6).withValues(alpha: 0.5)
              : (_selectedDisposition == ProductDisposition.donated
                  ? const Color(0xFFEC4899).withValues(alpha: 0.5)
                  : const Color(0xFF334155)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Titre section
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: _selectedDisposition == ProductDisposition.sold
                          ? const Color(0xFF8B5CF6).withValues(alpha: 0.2)
                          : (_selectedDisposition == ProductDisposition.donated
                              ? const Color(0xFFEC4899).withValues(alpha: 0.2)
                              : const Color(0xFF10B981).withValues(alpha: 0.2)),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      _selectedDisposition == ProductDisposition.sold
                          ? Icons.sell_rounded
                          : (_selectedDisposition == ProductDisposition.donated
                              ? Icons.card_giftcard_rounded
                              : Icons.inventory_2_outlined),
                      size: 18,
                      color: _selectedDisposition == ProductDisposition.sold
                          ? const Color(0xFFA78BFA)
                          : (_selectedDisposition == ProductDisposition.donated
                              ? const Color(0xFFF472B6)
                              : const Color(0xFF34D399)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    "Devenir du produit",
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              // Badge statut actuel
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: widget.item.isSold
                      ? const Color(0xFF8B5CF6).withValues(alpha: 0.2)
                      : (widget.item.isDonated
                          ? const Color(0xFFEC4899).withValues(alpha: 0.2)
                          : const Color(0xFF334155)),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: widget.item.isSold
                        ? const Color(0xFF8B5CF6).withValues(alpha: 0.5)
                        : (widget.item.isDonated
                            ? const Color(0xFFEC4899).withValues(alpha: 0.5)
                            : const Color(0xFF475569)),
                  ),
                ),
                child: IconText(
                  widget.item.isSold
                      ? Icons.sell_rounded
                      : (widget.item.isDonated ? Icons.card_giftcard_rounded : Icons.home_rounded),
                  widget.item.isSold
                      ? "Vendu (${widget.item.formattedResalePrice})"
                      : (widget.item.isDonated ? "Donné" : "Conservé"),
                  style: TextStyle(
                    color: widget.item.isSold
                        ? const Color(0xFFA78BFA)
                        : (widget.item.isDonated ? const Color(0xFFF472B6) : Colors.white70),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Sélecteur : Conservé / Vendu / Donné
          Row(
            children: [
              _buildTypeButton(
                disposition: ProductDisposition.kept,
                label: "Conservé",
                icon: Icons.home_rounded,
                activeColor: const Color(0xFF10B981),
              ),
              const SizedBox(width: 8),
              _buildTypeButton(
                disposition: ProductDisposition.sold,
                label: "Vendu",
                icon: Icons.sell_rounded,
                activeColor: const Color(0xFF8B5CF6),
              ),
              const SizedBox(width: 8),
              _buildTypeButton(
                disposition: ProductDisposition.donated,
                label: "Donné",
                icon: Icons.card_giftcard_rounded,
                activeColor: const Color(0xFFEC4899),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Détails selon le type sélectionné
          if (_selectedDisposition == ProductDisposition.sold) ...[
            _buildSoldForm(dateFormat),
          ] else if (_selectedDisposition == ProductDisposition.donated) ...[
            _buildDonatedForm(dateFormat),
          ] else ...[
            _buildKeptInfo(),
          ],
        ],
      ),
    );
  }

  Widget _buildTypeButton({
    required ProductDisposition disposition,
    required String label,
    required IconData icon,
    required Color activeColor,
  }) {
    final isSelected = _selectedDisposition == disposition;

    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedDisposition = disposition),
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? activeColor.withValues(alpha: 0.15) : const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected ? activeColor : const Color(0xFF334155),
              width: isSelected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: isSelected ? activeColor : Colors.white60),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? Colors.white : Colors.white70,
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSoldForm(DateFormat dateFormat) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Ligne Prix & Date de vente
        Row(
          children: [
            // Champ Prix de vente (€)
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "Prix de vente :",
                    style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: const Color(0xFF334155)),
                    ),
                    child: TextField(
                      controller: _priceController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold),
                      decoration: const InputDecoration(
                        hintText: "0.00",
                        hintStyle: TextStyle(color: Colors.white24, fontSize: 13),
                        prefixIcon: Icon(Icons.euro_rounded, size: 15, color: Color(0xFFA78BFA)),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),

            // Sélecteur Date de vente
            Expanded(
              flex: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "Date de vente :",
                    style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 6),
                  InkWell(
                    onTap: _selectDate,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0F172A),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFF334155)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.calendar_today_rounded, size: 14, color: Color(0xFFA78BFA)),
                          const SizedBox(width: 8),
                          Text(
                            dateFormat.format(_selectedDate),
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Sélecteur Plateforme / Marketplace
        const Text(
          "Plateforme de vente :",
          style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: kFrenchMarketplaces.map((platform) {
            final isSelected = _selectedPlatform == platform;
            return ChoiceChip(
              label: Text(platform),
              selected: isSelected,
              selectedColor: const Color(0xFF8B5CF6),
              backgroundColor: const Color(0xFF0F172A),
              labelStyle: TextStyle(
                color: isSelected ? Colors.white : Colors.white70,
                fontSize: 11,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
              side: BorderSide(
                color: isSelected ? const Color(0xFF8B5CF6) : const Color(0xFF334155),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              visualDensity: VisualDensity.compact,
              onSelected: (val) {
                if (val) {
                  setState(() => _selectedPlatform = platform);
                }
              },
            );
          }).toList(),
        ),

        // Champ personnalisé si "Autre"
        if (_selectedPlatform == 'Autre') ...[
          const SizedBox(height: 8),
          Container(
            height: 38,
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF334155)),
            ),
            child: TextField(
              controller: _platformController,
              style: const TextStyle(color: Colors.white, fontSize: 12),
              decoration: const InputDecoration(
                hintText: "Nom de la plateforme / acheteur...",
                hintStyle: TextStyle(color: Colors.white24, fontSize: 12),
                contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: InputBorder.none,
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),

        // Bouton Enregistrer Vente
        SizedBox(
          width: double.infinity,
          height: 38,
          child: ElevatedButton.icon(
            onPressed: _isSaving ? null : _saveDisposition,
            icon: _isSaving
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.check_rounded, size: 16),
            label: Text(
              _isSaving ? "Enregistrement..." : "Enregistrer la vente",
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF8B5CF6),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDonatedForm(DateFormat dateFormat) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Destinataire / Bénéficiaire
        const Text(
          "Bénéficiaire du don :",
          style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 6),
        Container(
          height: 40,
          decoration: BoxDecoration(
            color: const Color(0xFF0F172A),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF334155)),
          ),
          child: TextField(
            controller: _recipientController,
            style: const TextStyle(color: Colors.white, fontSize: 13),
            decoration: const InputDecoration(
              hintText: "Ex : Famille, Amis, Association Emmaüs, Secours Populaire...",
              hintStyle: TextStyle(color: Colors.white24, fontSize: 12),
              prefixIcon: Icon(Icons.person_outline_rounded, size: 16, color: Color(0xFFF472B6)),
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            ),
          ),
        ),
        const SizedBox(height: 8),

        // Raccourcis rapides destinataire
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            _buildRecipientChip(Icons.family_restroom_rounded, "Famille"),
            _buildRecipientChip(Icons.handshake_outlined, "Amis / Voisins"),
            _buildRecipientChip(Icons.account_balance_outlined, "Association (Emmaüs...)"),
            _buildRecipientChip(Icons.recycling_rounded, "Recyclage / Don libre"),
          ],
        ),
        const SizedBox(height: 12),

        // Date du don
        const Text(
          "Date du don :",
          style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 6),
        InkWell(
          onTap: _selectDate,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF334155)),
            ),
            child: Row(
              children: [
                const Icon(Icons.calendar_today_rounded, size: 14, color: Color(0xFFF472B6)),
                const SizedBox(width: 8),
                Text(
                  dateFormat.format(_selectedDate),
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Bouton Enregistrer Don
        SizedBox(
          width: double.infinity,
          height: 38,
          child: ElevatedButton.icon(
            onPressed: _isSaving ? null : _saveDisposition,
            icon: _isSaving
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.check_rounded, size: 16),
            label: Text(
              _isSaving ? "Enregistrement..." : "Enregistrer le don",
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEC4899),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ),
      ],
    );
  }

  /// Raccourci de destinataire : remplit le champ avec le libellé, sans symbole.
  Widget _buildRecipientChip(IconData icon, String label) {
    return InkWell(
      onTap: () {
        setState(() {
          _recipientController.text = label;
        });
      },
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xFF0F172A),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0xFF334155)),
        ),
        child: IconText(
          icon,
          label,
          style: const TextStyle(color: Colors.white60, fontSize: 11),
        ),
      ),
    );
  }

  Widget _buildKeptInfo() {
    final wasModified = widget.item.disposition != ProductDisposition.kept;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          "Ce produit est conservé pour votre usage personnel au foyer.",
          style: TextStyle(color: Colors.white60, fontSize: 12, height: 1.3),
        ),
        if (wasModified) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 36,
            child: OutlinedButton.icon(
              onPressed: _isSaving ? null : _saveDisposition,
              icon: _isSaving
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.undo_rounded, size: 14),
              label: const Text("Confirmer la remise en \"Conservé\"", style: TextStyle(fontSize: 11)),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF10B981),
                side: const BorderSide(color: Color(0xFF10B981)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
