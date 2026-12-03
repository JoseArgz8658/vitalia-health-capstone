import 'package:flutter/material.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../core/auth_api.dart';
import '../../core/tema_vitalia.dart';
import 'sil_record_picker.dart';
import 'sil_workspace.dart';
import 'sil_activation_links.dart';
import 'sil_operator_workbench.dart';
import 'sil_admin_sites.dart';
import 'sil_admin_operator_dialog.dart';
import 'sil_admin_visuals.dart';
import 'sil_patient_search_dialog.dart';
import 'sil_main_clinical_panel.dart';
import 'operator_design.dart';
import 'operator_guided_flow.dart';

/// Estación de trabajo integrada a Vitalia original.
/// Sin simuladores ni entidades ficticias de laboratorio.
class SilPrincipalPage extends StatefulWidget {
  const SilPrincipalPage({
    super.key,
    required this.api,
    required this.role,
    this.email,
    required this.onExpired,
    required this.onLogout,
  });

  final AuthApi api;
  final String role;
  final String? email;
  final VoidCallback onExpired;
  final VoidCallback onLogout;

  @override
  State<SilPrincipalPage> createState() => _SilPrincipalPageState();
}

enum _StationSection { dashboard, orders, requests, patients, clinical, review }
enum _AdminSection { laboratories, sites, operators, activity }

class _SilPrincipalPageState extends State<SilPrincipalPage> {
  final _name = TextEditingController();
  final _inviteEmail = TextEditingController();
  final _staffAccount = TextEditingController();
  List<Map<String,dynamic>> _labStaff = [];
  bool _staffLoaded = false;
  final _invitedPatientEmail = TextEditingController();
  final _patientSearch = TextEditingController();
  List<Map<String,dynamic>> _patients = [];
  int _patientOffset = 0;
  bool _morePatients = false;
  String _activePatientSearch = '';
  final _evidence = TextEditingController();
  Map<String,dynamic>? _manualPatient;
  String? _patientInviteStatus;
  final _requestPatient = TextEditingController();
  final _requestInviteEmail = TextEditingController();
  final _requestIdentityEvidence = TextEditingController();
  bool _requestPatientVerified = false;
  String? _requestPatientStatus;
  List<Map<String,dynamic>> _pendingRequests = [];
  String? _pendingRequestId;
  Map<String,dynamic> _requestIdentitySuggestions = {};
  final _requestExams = <String>{};
  bool _attachToExistingOrder = false;
  String? _requestPreviewNotice;
  Map<String, dynamic>? _requestPreview;
  bool _readingRequestPdf = false;
  final _requestPrescriber = TextEditingController();
  final _requestDate = TextEditingController();
  final _reportProfessional = TextEditingController();
  final _reportReference = TextEditingController();
  final _reportDate = TextEditingController();
  _StationSection _activeSection = _StationSection.dashboard;
  _AdminSection _adminSection = _AdminSection.laboratories;
  bool _verifiedPatient = false;
  bool _useAdmissionRecord = false;
  bool _useRequestAdmissionRecord = false;
  bool _externallyAuthorized = false;
  bool _confirmedMatch = false;
  bool _reviewConfirmed = false;
  bool _reviewPdfDownloaded = false;
  String? _labId;
  String? _requestOrderId;
  XFile? _medicalRequestFile;
  bool _requestIdentityChecked=false;
  bool _requestHumanChecked=false;
  String? _uploadOrderId;
  final _uploadOrderSearch = TextEditingController();
  List<Map<String, dynamic>> _uploadOrderResults = [];
  String _uploadSearchTerm = '';
  String _uploadSite = '';
  int _uploadOffset = 0;
  bool _uploadHasMore = false;
  bool _uploadSearchLoaded = false;
  String? _reviewOrderId;
  Map<String,dynamic>? _reviewSelectedOrder;
  List<Map<String,dynamic>> _reviewOrders = [];
  int _reviewOffset = 0;
  String _reviewSearch = '';
  final _reviewSearchInput = TextEditingController();
  final _reviewDetailKey = GlobalKey();
  final _reviewDownloadFocus = FocusNode();
  bool _moreReviewOrders = false;
  static const _reviewPageSize = 8;
  String _reviewSite = '';
  String _orderSite = '';
  List<Map<String, dynamic>> _operatorSites = [];
  static const _patientPageSize = 10;
  XFile? _pdf;
  List<Map<String,dynamic>> _labs = [];
  List<Map<String,dynamic>> _orders = [];
  // Totales calculados por PostgreSQL; null = aún no disponible.
  Map<String,int>? _operatorSummary;
  int _summaryCount(String key,int fallback) =>
      _operatorSummary?[key] ?? fallback;
  final _orderSearch = TextEditingController();
  List<Map<String,dynamic>> _orderPage = [];
  Map<String,dynamic>? _clinicalOrder;
  String _activeOrderSearch = '';
  String _orderStatus = '';
  Map<String,dynamic>? _ordersPatient;
  int _orderOffset = 0;
  bool _moreOrders = false;
  static const _orderPageSize = 10;

  Iterable<Map<String,dynamic>> get _workflowOrders => {
    if (_clinicalOrder != null) _clinicalOrder!['id']: _clinicalOrder!,
    for (final order in _orderPage) order['id']: order,
    for (final order in _uploadOrderResults) order['id']: order,
    for (final order in _orders) order['id']: order,
  }.values;

  Iterable<Map<String, dynamic>> get _uploadChoices {
    if (_uploadSearchLoaded) return _uploadOrderResults
        .where((order) => order['status'] == 'registered');
    final registered = _workflowOrders
        .where((order) => order['status'] == 'registered' &&
            (_uploadSite.isEmpty || order['siteId'] == _uploadSite))
        .toList();
    return {
      for (final order in registered.take(10)) order['id']: order,
      for (final order in registered.where((row) => row['id'] == _uploadOrderId))
        order['id']: order,
    }.values;
  }

  final _codes = <String>{'glicemia'};
  bool _busy = false;
  String? _notice;
  ({String label, VoidCallback run})? _noticeAction;
  String? _error;
  static const _catalog = [
    ('hemograma','Hemograma'),
    ('perfil_lipidico','Perfil lipídico'),
    ('glicemia','Glicemia'),
    ('hba1c','HbA1c'),
    ('perfil_renal','Perfil renal'),
    ('perfil_hepatico','Perfil hepático'),
  ];

  bool get _admin => widget.role=='administrador';
  bool get _operator => widget.role=='operador_laboratorio';
  bool get _canReview => _operator && _labs.any(
    (lab)=>lab['id']==_labId && lab['canReviewReports']==true,
  );
  bool _isReviewable(Map<String,dynamic> order) =>
    order['status']=='report_attached';

  @override
  void initState(){
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted)_execute(_loadLabs,showNotice:false);
    });
  }

  @override
  void dispose(){
    for(final ctrl in [
      _name,_inviteEmail,_staffAccount,_invitedPatientEmail,_patientSearch,_orderSearch,_uploadOrderSearch,_reviewSearchInput,_evidence,
      _requestPatient,_requestInviteEmail,_requestIdentityEvidence,
      _requestPrescriber,_requestDate,
      _reportProfessional,_reportReference,_reportDate,
    ]){ctrl.dispose();}
    _reviewDownloadFocus.dispose();
    super.dispose();
  }

  Future<void> _execute(Future<void> Function() task,
      {bool showNotice=true}) async {
    if(_busy)return;
    setState((){_busy=true;_error=null;_notice=null;_noticeAction=null;});
    try{
      await task();
      if(mounted && showNotice)setState(()=>_notice='Operación registrada correctamente.');
    }on AuthFailure catch(error){
      if(!mounted)return;
      if(error.status==401){
        widget.onExpired();
      }else{
        setState(()=>_error=error.message);
      }
    }catch(_){
      if(mounted)setState(()=>_error='No pudimos completar la operación. Comprueba la conexión.');
    }finally{
      if(mounted)setState(()=>_busy=false);
    }
  }

  Future<({Map<String, dynamic>? lab, List<String> sites})> _operatorProfile() async {
    final selected = _labId;
    final data = await widget.api.silMainRequest('/labs');
    final labs = (data['laboratories'] as List? ?? [])
        .map((value) => Map<String, dynamic>.from(value as Map)).toList();
    final lab = labs.where((value) => value['id'] == selected).firstOrNull;
    final String? labId = lab?['id'] as String?;
    if (mounted && _labId == selected) {
      setState(() {
        _labs = labs;
        if (lab == null && selected != null) _resetLab(null);
        if (lab == null || lab['canReviewReports'] != true) {
          _setReviewSelection(null);
          if (_activeSection == _StationSection.review) {
            _activeSection = _StationSection.dashboard;
          }
        }
      });
    }
    if (labId == null) return (lab: null, sites: <String>[]);
    final directory = await widget.api.silMainRequest('/labs/$labId/sites');
    final sites = (directory['sites'] as List? ?? [])
        .map((site) => (site as Map)['name']).whereType<String>().toList();
    return (lab: lab, sites: sites);
  }

  Future<void> _openOperatorProfile() async {
    var request = _operatorProfile();
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: const Text('Mi perfil y permisos'),
          content: SizedBox(
            width: 430,
            child: FutureBuilder(
              future: request,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator(semanticsLabel: 'Consultando permisos');
                }
                if (snapshot.hasError) {
                  final failure = snapshot.error;
                  return Semantics(
                    liveRegion: true,
                    child: Text(failure is AuthFailure
                        ? failure.message : 'No pudimos consultar tus permisos.'),
                  );
                }
                final profile = snapshot.data!;
                final lab = profile.lab;
                final canReview = lab?['canReviewReports'] == true;
                final sites = profile.sites;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _permissionSection(
                      Icons.badge_outlined, 'Cuenta', [
                        if (widget.email case final String email) SelectableText(email),
                        const Text('Operador de laboratorio'),
                        Text(lab == null ? 'Vinculación no disponible' : 'Vinculación activa'),
                        if (DateTime.tryParse('${lab?['linkedAt']}') case final DateTime date)
                          Text('Vinculado desde ${MaterialLocalizations.of(context).formatMediumDate(date.toLocal())}'),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _permissionSection(
                      Icons.business_outlined, 'Laboratorio y sedes', [
                        Text(lab?['displayName'] as String? ?? 'Sin vínculo activo'),
                        if (lab != null)
                          Text(lab['siteAccessMode'] == 'all'
                              ? 'Acceso a todas las sedes activas'
                              : 'Acceso a las sedes asignadas'),
                        if (lab != null && sites.isEmpty) const Text('Sin sedes activas disponibles'),
                        for (final site in sites) Text('• $site'),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _permissionSection(
                      Icons.shield_outlined, 'Permisos vigentes', [
                        if (lab != null)
                          const Text('Consulta de pacientes, recepción de solicitudes y gestión de órdenes en el alcance autorizado.'),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: SilWorkspaceStatus(
                            label: canReview
                                ? 'Revisión y publicación habilitadas'
                                : 'Revisión y publicación sin permiso',
                            positive: canReview,
                          ),
                        ),
                        if (!canReview && lab != null)
                          const Text('Solicita autorización al administrador de este laboratorio.'),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => update(() => request = _operatorProfile()),
              child: const Text('Actualizar permisos')),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cerrar')),
          ],
        ),
      ),
    );
  }

  Widget _permissionSection(IconData icon, String title, List<Widget> fields) =>
      SilWorkspaceSurface(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(icon, color: ColoresVitalia.azul),
              const SizedBox(width: 8),
              Expanded(child: Semantics(header: true, child: Text(title,
                style: Theme.of(context).textTheme.titleSmall))),
            ]),
            for (final field in fields)
              Padding(padding: const EdgeInsets.only(top: 6), child: field),
          ],
        ),
      );

  Future<void> _loadLabs() async {
    final data=await widget.api.silMainRequest('/labs');
    final labs=(data['laboratories'] as List? ?? [])
      .map((v)=>Map<String,dynamic>.from(v as Map)).toList();
    if(!mounted)return;
    final selected=labs.any((lab)=>lab['id']==_labId)
      ? _labId
      : labs.isEmpty?null:labs.first['id'] as String?;
    setState((){
      _labs=labs;
      if (selected != _labId) _resetLab(selected);
      if (_operator && !_canReview) {
        _setReviewSelection(null);
        if (_activeSection == _StationSection.review) {
          _activeSection = _StationSection.dashboard;
        }
      }
    });
    // Administración carga el personal del laboratorio de forma independiente.
    // Órdenes y derivaciones se consultan desde la estación del operador.
    if (_operator) {
      await _loadOrders();
      await _loadPendingRequests();
      await _loadOperatorSites();
    } else if (_admin && _labId != null) {
      await _loadStaff();
    }
  }

  /// Consulta cifras completas del laboratorio; nunca se atribuyen totales
  /// al subconjunto de 50 órdenes visible en la estación.
  Future<void> _refreshOperatorSummary() async {
    final lab = _labId;
    if (!_operator || lab == null) {
      if (mounted) setState(() => _operatorSummary = null);
      return;
    }
    // Al cambiar de laboratorio o refrescar, no mostrar cifras caducadas.
    if (mounted) setState(() => _operatorSummary = null);
    try {
      final response = await widget.api.silMainRequest('/labs/$lab/summary');
      if (!mounted || lab != _labId) return;
      final raw = response['summary'];
      if (raw is! Map) return;
      const fields = [
        'ordersTotal','registered','inReview','published','pendingRequests',
      ];
      final parsed = <String,int>{};
      for (final field in fields) {
        final value = raw[field];
        if (value is! int || value < 0) return;
        parsed[field] = value;
      }
      setState(() => _operatorSummary = parsed);
    } on AuthFailure catch (error) {
      if (error.status == 401) rethrow;
      // El trabajo operativo sigue disponible, pero no se presentan
      // estimaciones como estadísticas completas.
    } catch (_) {
      // Las listas recientes siguen disponibles con su alcance identificado.
    }
  }

  Future<void> _loadPendingRequests() async {
    final lab=_labId;
    if(!_operator||lab==null) {
      if(mounted)setState(()=>_pendingRequests=[]);
      return;
    }
    final data=await widget.api.silMainRequest(
      '/labs/$lab/medical-requests/pending?limit=50&offset=0');
    if(!mounted||_labId!=lab)return;
    setState(()=>_pendingRequests=(data['pending'] as List? ?? [])
      .map((row)=>Map<String,dynamic>.from(row as Map)).toList());
    await _refreshOperatorSummary();
  }

  // Lista de operadores que ya tienen acceso al laboratorio actual.
  // Nunca incluye contraseñas ni códigos de invitación.
  Future<void> _loadStaff() async {
    final lab=_labId;
    if(!_admin || lab==null){
      if (mounted) setState(() {
        _labStaff = [];
        _staffLoaded = false;
      });
      return;
    }
    final result=await widget.api.silMainRequest('/labs/$lab/staff');
    if(!mounted || _labId!=lab)return;
    setState(() {
      _labStaff = (result['staff'] as List? ?? [])
        .map((value) => Map<String, dynamic>.from(value as Map)).toList();
      _staffLoaded = true;
    });
  }

  Future<void> _loadOrders() async {
    final lab=_labId;
    if(lab==null){
      if(mounted)setState(()=>_orders=[]);
      return;
    }
    final data=await widget.api.silMainRequest('/labs/$lab/orders?limit=50&offset=0');
    final orders=(data['orders'] as List? ?? [])
      .map((v)=>Map<String,dynamic>.from(v as Map)).toList();
    if(!mounted || _labId != lab)return;
    setState(() {
      _orders = orders;
      _validateOrderSelections();
    });
    if (_activeSection == _StationSection.orders || _admin || _orderPage.isNotEmpty) {
      await _loadOrderPage(offset: _orderOffset);
    }
    if (_operator) await _refreshOperatorSummary();
  }

  Future<void> _searchUploadOrders({int offset = 0, String? search}) async {
    final lab = _labId;
    if (lab == null) return;
    final term = search ?? _uploadSearchTerm;
    final site = _uploadSite;
    final query = Uri(queryParameters: {
      'limit': '30',
      'offset': '$offset',
      'status': 'registered',
      if (term.isNotEmpty) 'search': term,
      if (site.isNotEmpty) 'siteId': site,
    }).query;
    final response = await widget.api.silMainRequest('/labs/$lab/orders?$query');
    if (!mounted || lab != _labId || site != _uploadSite) return;
    final orders = (response['orders'] as List? ?? [])
        .map((row) => Map<String, dynamic>.from(row as Map)).toList();
    setState(() {
      _uploadOrderResults = orders;
      _uploadOffset = offset;
      _uploadSearchTerm = term;
      _uploadHasMore = response['hasMore'] == true;
      _uploadSearchLoaded = true;
      if (_uploadOrderId != null && !_uploadChoices.any((row) => row['id'] == _uploadOrderId)) {
        _selectUploadOrder(null);
      }
    });
  }

  void _clearUploadDocument() {
    _pdf = null;
    _externallyAuthorized = false;
    _confirmedMatch = false;
    _reportReference.clear();
    _reportProfessional.clear();
    _reportDate.clear();
  }

  void _selectUploadOrder(String? id) {
    if (_uploadOrderId == id) return;
    _uploadOrderId = id;
    _clearUploadDocument();
  }

  void _validateOrderSelections() {
    if (_uploadOrderId != null && !_uploadChoices.any((order) =>
        order['id'] == _uploadOrderId)) {
      _selectUploadOrder(null);
    }
    if (!_workflowOrders.any((order) =>
        order['id'] == _requestOrderId && order['status'] == 'registered')) {
      _requestOrderId = null;
      _requestIdentityChecked = false;
      _requestHumanChecked = false;
    }
    if (!_workflowOrders.any((order) =>
        order['id'] == _reviewOrderId && _isReviewable(order)) &&
        !_reviewOrders.any((order) =>
            order['id'] == _reviewOrderId && _isReviewable(order)) &&
        (_reviewSelectedOrder == null ||
            _reviewSelectedOrder!['id'] != _reviewOrderId ||
            !_isReviewable(_reviewSelectedOrder!))) {
      _reviewOrderId = null;
      _reviewSelectedOrder = null;
      _reviewPdfDownloaded = false;
      _reviewConfirmed = false;
    }
  }

  Future<void> _loadOrderPage({required int offset, String? search, String? status}) async {
    final lab = _labId;
    if (lab == null) return;
    final term = search ?? _activeOrderSearch;
    final state = status ?? _orderStatus;
    final site = _orderSite;
    final patient = _ordersPatient?['id'] as String?;
    final query = Uri(queryParameters: {
      'limit': '$_orderPageSize', 'offset': '$offset',
      if (term.isNotEmpty) 'search': term,
      if (state.isNotEmpty) 'status': state,
      if (patient != null) 'patientId': patient,
      if (site.isNotEmpty) 'siteId': site,
    }).query;
    final data = await widget.api.silMainRequest('/labs/$lab/orders?$query');
    if (!mounted || _labId != lab) return;
    final orders = (data['orders'] as List? ?? [])
        .map((entry) => Map<String,dynamic>.from(entry as Map)).toList();
    if (orders.isEmpty && offset > 0) {
      await _loadOrderPage(offset: 0, search: term, status: state);
      return;
    }
    setState(() {
      _orderPage = orders;
      _orderOffset = offset;
      _activeOrderSearch = term;
      _orderStatus = state;
      _moreOrders = data['hasMore'] == true;
      _validateOrderSelections();
    });
  }

  // La revisión consulta órdenes filtradas directamente al backend.
  // No depende de las últimas 50 órdenes que muestra el resumen.
  Future<void> _loadReviewPage({required int offset}) async {
    final lab = _labId;
    if (lab == null || !_canReview) {
      if (mounted) setState(() {
        _reviewOrders = [];
        _reviewOffset = 0;
        _moreReviewOrders = false;
      });
      return;
    }
    final query = Uri(queryParameters: {
      'limit': '$_reviewPageSize',
      'offset': '$offset',
      'status': 'report_attached',
      if (_reviewSearch.isNotEmpty) 'search': _reviewSearch,
      if (_reviewSite.isNotEmpty) 'siteId': _reviewSite,
    }).query;
    final data = await widget.api.silMainRequest('/labs/$lab/orders?$query');
    if (!mounted || _labId != lab || !_canReview) return;
    final orders = (data['orders'] as List? ?? [])
        .map((entry) => Map<String,dynamic>.from(entry as Map))
        .where(_isReviewable).toList();
    if (orders.isEmpty && offset > 0) {
      await _loadReviewPage(offset: 0);
      return;
    }
    setState(() {
      _reviewOrders = orders;
      _reviewOffset = offset;
      _moreReviewOrders = data['hasMore'] == true;
      if (_reviewOrderId != null &&
          !orders.any((order) => order['id'] == _reviewOrderId) &&
          _reviewSelectedOrder?['id'] != _reviewOrderId) {
        _reviewOrderId = null;
        _reviewPdfDownloaded = false;
        _reviewConfirmed = false;
      }
    });
  }

  Future<void> _changeReviewPage(int offset) async {
    if (offset != _reviewOffset) {
      // Nunca arrastrar una confirmación de revisión entre páginas.
      setState(() {
        _reviewOrderId = null;
        _reviewSelectedOrder = null;
        _reviewPdfDownloaded = false;
        _reviewConfirmed = false;
      });
    }
    await _loadReviewPage(offset: offset);
  }

  void _showPatientOrders(Map<String,dynamic>? patient) {
    if (_busy) return;
    setState(() {
      _ordersPatient = patient;
      _orderSite = '';
      _orderSearch.clear();
      _activeOrderSearch = '';
      _orderStatus = '';
      _orderOffset = 0;
      _orderPage = [];
      _moreOrders = false;
      _validateOrderSelections();
      _activeSection = _StationSection.orders;
    });
    _execute(() => _loadOrderPage(offset: 0), showNotice: false);
  }

  bool _preadmissionEnabled = false;

  void _resetLab(String? value) {
    _noticeAction = null;
    _notice = null;
    _labId = value;
    _preadmissionEnabled = false;
    _operatorSites = [];
    _orderSite = '';
    _reviewSite = '';
    _labStaff = [];
    _staffLoaded = false;
    _staffAccount.clear();
    _activeSection = _StationSection.dashboard;
    _patients = [];
    _patientSearch.clear();
    _activePatientSearch = '';
    _patientOffset = 0;
    _morePatients = false;
    _orders = [];
    _operatorSummary = null;
    _orderPage = [];
    _clinicalOrder = null;
    _ordersPatient = null;
    _orderSearch.clear();
    _manualPatient = null;
    _patientInviteStatus = null;
    _useAdmissionRecord = false;
    _useRequestAdmissionRecord = false;
    _activeOrderSearch = '';
    _orderStatus = '';
    _orderOffset = 0;
    _moreOrders = false;
    for (final controller in [
      _invitedPatientEmail, _evidence, _requestPatient,
      _requestInviteEmail, _requestIdentityEvidence, _requestPrescriber,
      _requestDate, _reportProfessional, _reportReference, _reportDate,
    ]) {
      controller.clear();
    }
    _verifiedPatient = false;
    _requestPatientVerified = false;
    _requestPatientStatus = null;
    _pendingRequestId = null;
    _pendingRequests = [];
    _requestIdentitySuggestions = {};
    _requestOrderId = null;
    _attachToExistingOrder = false;
    _requestExams.clear();
    _requestPreviewNotice = null;
    _requestPreview = null;
    _medicalRequestFile = null;
    _requestIdentityChecked = false;
    _requestHumanChecked = false;
    _uploadOrderId = null;
    _uploadOrderSearch.clear();
    _uploadOrderResults = [];
    _uploadSearchTerm = '';
    _uploadSite = '';
    _uploadOffset = 0;
    _uploadHasMore = false;
    _uploadSearchLoaded = false;
    _pdf = null;
    _externallyAuthorized = false;
    _confirmedMatch = false;
    _reviewOrderId = null;
    _reviewSelectedOrder = null;
    _reviewOrders = [];
    _reviewOffset = 0;
    _reviewSearch = '';
    _reviewSearchInput.clear();
    _moreReviewOrders = false;
    _reviewPdfDownloaded = false;
    _reviewConfirmed = false;
  }

  void _selectLab(String? value) {
    if (value == _labId || _busy) return;
    setState(() => _resetLab(value));
    _execute(() async {
      if (_operator) {
        await _loadOrders();
        await _loadPendingRequests();
        await _loadOperatorSites();
      } else if (_admin) {
        await _loadStaff();
      }
    },showNotice:false);
  }

  Future<void> _loadOperatorSites() async {
    final lab = _labId;
    if (lab == null) return;
    final response = await widget.api.silMainRequest('/labs/$lab/sites');
    if (!mounted || _labId != lab) return;
    final sites = (response['sites'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .where((site) => site['id'] is String && site['name'] is String)
        .toList();
    setState(() {
      _operatorSites = sites;
      if (!sites.any((site) => site['id'] == _orderSite)) _orderSite = '';
      if (!sites.any((site) => site['id'] == _reviewSite)) _reviewSite = '';
      if (_uploadSite.isNotEmpty && !sites.any((site) => site['id'] == _uploadSite)) {
        _uploadSite = '';
        _uploadOrderResults = [];
        _uploadSearchLoaded = false;
        _selectUploadOrder(null);
      }
    });
  }

  Widget _siteFilter(String selected, ValueChanged<String> update, {String label = 'Sede'}) =>
      DropdownButtonFormField<String>(
        key: ValueKey((_labId, selected)),
        initialValue: _operatorSites.any((site) => site['id'] == selected) ? selected : '',
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem(value: '', child: Text('Todas las sedes')),
          for (final site in _operatorSites)
            DropdownMenuItem(
              value: site['id'] as String,
              child: Text(site['name'] as String),
            ),
        ],
        onChanged: _busy ? null : (value) => update(value ?? ''),
      );

  String? _requireUuid(String value) {
    final normalized=value.trim().toLowerCase();
    return RegExp(r'^[a-f0-9-]{36}$').hasMatch(normalized)
      ?normalized:null;
  }

  Future<void> _createLab() async {
    final name=_name.text.trim();
    if(name.length<3)throw const AuthFailure('Ingresa el nombre del laboratorio.');
    await widget.api.silMainRequest('/labs',body:{'displayName':name});
    _name.clear();
    await _loadLabs();
  }

  Future<void> _manageOperator({Map<String,dynamic>? member}) async {
    final lab = _labId;
    if (!_admin || _busy || lab == null) return;
    // El diálogo no debe mantener el indicador global de carga animándose:
    // Flutter necesita estabilizar el árbol mientras el usuario decide.
    Map<String,dynamic>? dialog;
    try {
      dialog = await SilAdminOperatorDialog.open(
        context: context,api: widget.api,labId: lab,
        labName: _labs.where((item) => item['id'] == lab)
            .firstOrNull?['displayName'] as String? ?? 'Laboratorio',
        member: member,
      );
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) {
        widget.onExpired();
      } else {
        setState(() => _error = error.message);
      }
      return;
    } catch (_) {
      if (mounted) setState(() => _error =
          'No se pudieron cargar las sedes del laboratorio.');
      return;
    }
    if (dialog == null || !mounted || lab != _labId) return;
    final siteAccess = Map<String,dynamic>.from(dialog['siteAccess'] as Map);
    final email = dialog['email'] as String;
    final isExisting = dialog['existing'] == true;
    await _execute(() async {
      if (member != null) {
        await widget.api.silMainRequest('/labs/$lab/staff/sites',body: {
          'accountId': member['accountId'], 'siteAccess': siteAccess,
        });
        await _loadStaff();
        if (mounted && lab == _labId) {
          setState(() => _notice = 'Sedes del operador actualizadas.');
        }
      } else if (isExisting) {
        _staffAccount.text = email;
        await _grantStaff(siteAccess: siteAccess);
        if (mounted && lab == _labId) {
          setState(() => _notice = 'Operador asociado y sedes asignadas.');
        }
      } else {
        _inviteEmail.text = email;
        await _inviteOperator(siteAccess: siteAccess);
      }
    },showNotice:false);
  }

  Future<void> _inviteOperator({Map<String,dynamic>? siteAccess}) async {
    final lab=_labId;
    final email=_inviteEmail.text.trim().toLowerCase();
    if(lab==null||!email.contains('@')||email.length>254){
      throw const AuthFailure('Selecciona laboratorio e ingresa un correo válido.');
    }
    final response=await widget.api.silMainRequest(
      '/labs/$lab/operator-invitations',
      body:{'email':email,if(siteAccess!=null)'siteAccess':siteAccess},
    );
    final invitation=Map<String,dynamic>.from(response['invitation'] as Map);
    final code=invitation['code'] as String;
    final activationLink=silActivationLink(page:Uri.base,patient:false);
    if(!mounted)return;
    await showDialog<void>(
      context:context,
      barrierDismissible:false,
      builder:(dialogContext)=>AlertDialog(
        title:const Text('Invitación creada'),
        content:SingleChildScrollView(
          child:ConstrainedBox(
            constraints:const BoxConstraints(maxWidth:480),
            child:Column(
              mainAxisSize:MainAxisSize.min,
              crossAxisAlignment:CrossAxisAlignment.start,
              children:[
                const Text(
                  'El código se muestra solo esta vez. Entrégalo al operador '
                  'por un canal oficial verificado, nunca por un chat público.',
                ),
                const SizedBox(height:15),
                SelectableText(
                  code,
                  style:const TextStyle(
                    fontWeight:FontWeight.w800,
                    fontSize:14,
                  ),
                ),
                const SizedBox(height:12),
                Text('Destinatario: $email'),
                const SizedBox(height:7),
                const Text(
                  'El operador debe abrir el enlace en su propio dispositivo, '
                  'ingresar su correo, código y una contraseña nueva. '
                  'La invitación vence en 24 horas.',
                  style:TextStyle(fontSize:12,height:1.45),
                ),
                const SizedBox(height:10),
                SelectableText(activationLink),
              ],
            ),
          ),
        ),
        actions:[
          TextButton.icon(
            onPressed:()=>Clipboard.setData(ClipboardData(text:code)),
            icon:const Icon(Icons.copy_outlined),
            label:const Text('Copiar código'),
          ),
          TextButton.icon(
            onPressed:()=>Clipboard.setData(
              ClipboardData(text:activationLink)),
            icon:const Icon(Icons.link_outlined),
            label:const Text('Copiar enlace'),
          ),
          FilledButton(
            onPressed:()=>Navigator.of(dialogContext).pop(),
            child:const Text('He guardado el código'),
          ),
        ],
      ),
    );
    _inviteEmail.clear();
  }

  Future<void> _grantStaff({Map<String,dynamic>? siteAccess}) async {
    final lab = _labId;
    final email = _staffAccount.text.trim().toLowerCase();
    if (lab == null || !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      throw const AuthFailure('Selecciona el laboratorio e ingresa un correo válido.');
    }
    try {
      await widget.api.silMainRequest('/labs/$lab/staff', body: {
        'email': email,if(siteAccess!=null)'siteAccess':siteAccess,
      });
    } on AuthFailure catch (error) {
      if (error.status == 404) {
        throw const AuthFailure('No hay un operador activo con ese correo. Si aún no tiene cuenta, usa Invitar operador.');
      }
      if (error.status == 409) {
        throw const AuthFailure('La cuenta ya está vinculada al laboratorio. Revisa su estado en el directorio.');
      }
      rethrow;
    }
    _staffAccount.clear();
    await _loadStaff();
  }

  Future<void> _setReviewPermission(String rawAccountId, String email, bool enabled) async {
    final lab=_labId,accountId=_requireUuid(rawAccountId);
    if(lab==null||accountId==null){
      throw const AuthFailure('Selecciona un laboratorio y un operador.');
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(enabled ? 'Autorizar revisión de informes' : 'Retirar permiso de revisión'),
        content: Text(
          '$email · ${_labs.firstWhere((item) => item['id'] == lab)['displayName']}\n'
          '${enabled ? 'Podrá revisar y publicar informes ya autorizados.' : 'Conservará el acceso al laboratorio y dejará de revisar y publicar informes.'}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Confirmar permiso')),
        ],
      ),
    );
    if (accepted != true || !mounted || _labId != lab) return;
    await _execute(() async {
      await widget.api.silMainRequest('/labs/$lab/staff/review-permission', body: {
        'accountId': accountId,
        'enabled': enabled,
      });
      await _loadStaff();
    });
  }

  // Control exclusivo de la membresía del laboratorio seleccionado.
  Future<void> _confirmStaffMembership(
      String rawAccountId,String email,bool enabled) async {
    final lab=_labId,accountId=_requireUuid(rawAccountId);
    if(!_admin||_busy||lab==null||accountId==null)return;
    final accepted=await showDialog<bool>(
      context:context,
      builder:(dialogContext)=>AlertDialog(
        title:Text(enabled?'¿Restablecer acceso?':'¿Suspender acceso?'),
        content:Text(enabled
          ? 'Se restablecerá el acceso de $email a este laboratorio. '
            'El permiso de revisión no se recupera automáticamente.'
          : 'Se suspenderá el acceso de $email a este laboratorio. '
            'No se eliminará la cuenta ni se afectarán otros laboratorios. '
            'También se retirará su permiso de revisión.'),
        actions:[
          TextButton(
            onPressed:()=>Navigator.pop(dialogContext,false),
            child:const Text('Cancelar'),
          ),
          FilledButton(
            onPressed:()=>Navigator.pop(dialogContext,true),
            child:Text(enabled?'Confirmar reactivación':'Confirmar suspensión'),
          ),
        ],
      ),
    );
    if(accepted!=true||!mounted||lab!=_labId)return;
    await _execute(() async {
      await widget.api.silMainRequest('/labs/$lab/staff/membership',body:{
        'accountId':accountId,'active':enabled,
      });
      if(!mounted||lab!=_labId)return;
      await _loadStaff();
      if(mounted&&lab==_labId)setState(()=>_notice=enabled
          ? 'Acceso al laboratorio restablecido. Revisa los permisos.'
          : 'Acceso suspendido y registrado en auditoría.');
    },showNotice:false);
  }

  Future<void> _invitePatient({bool fromRequest = false}) async {
    final lab = _labId;
    final email = (fromRequest ? _requestInviteEmail : _invitedPatientEmail)
        .text.trim().toLowerCase();
    final reference = (fromRequest ? _requestIdentityEvidence : _evidence)
        .text.trim();
    final verified = fromRequest ? _requestPatientVerified : _verifiedPatient;
    if (fromRequest && _medicalRequestFile == null && _pendingRequestId == null) {
      throw const AuthFailure('Selecciona primero el PDF de la derivación.');
    }
    final useRecord = fromRequest ? _useRequestAdmissionRecord : _useAdmissionRecord;
    if (lab == null || !_validAdmissionEmail(email) || !verified ||
        (useRecord && (reference.length < 6 || reference.length > 150))) {
      throw const AuthFailure('Ingresa un correo válido y confirma la verificación de identidad.');
    }
    Map<String, dynamic> invite;
    try {
      invite = await widget.api.silMainRequest('/labs/$lab/patient-invitations', body: {
        'email': email, 'identityConfirmed': true,
        if (useRecord) 'identityReference': reference
        else 'identityMethod': 'in_person_document',
      });
    } on AuthFailure catch (error) {
      if (error.status == 409) {
        throw const AuthFailure('Ya existe una cuenta con ese correo. Pídele al paciente generar su código en Mi cuenta → Vincular mi cuenta.');
      }
      rethrow;
    }
    final delivery = invite['delivery'];
    final deliveryNotice = delivery == 'accepted'
        ? 'Gmail o el proveedor aceptó el envío. El paciente debe revisar su bandeja de entrada.'
        : delivery == 'failed'
          ? 'No se pudo enviar el correo. Entrega el código por un canal verificado.'
          : 'Envío por correo no disponible. Entrega el código por un canal verificado.';
    final activationLink=silActivationLink(page:Uri.base,patient:true);
    if (!mounted || _labId != lab) return;
    setState(() {
      if (fromRequest) {
        _requestPatientVerified = false;
        _requestIdentityEvidence.clear();
        _requestPatientStatus =
            'Invitación emitida. $deliveryNotice';
      } else {
        _verifiedPatient = false;
        _evidence.clear();
        _patientInviteStatus = 'Invitación pendiente de activación. $deliveryNotice';
      }
    });
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Invitación generada'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Destinatario: $email'),
            const SizedBox(height: 8),
            Text(deliveryNotice),
            if (invite['identityReference'] is String) ...[
              const SizedBox(height: 8),
              Text("Registro de admisión: ${invite['identityReference']}"),
            ],
            const SizedBox(height: 8),
            const Text('Código de activación · Vence en 24 horas.'),
            const SizedBox(height: 12),
            SelectableText(invite['code'] as String),
            const SizedBox(height: 12),
            const Text('Enlace de activación (no contiene el código):'),
            SelectableText(activationLink),
            if (fromRequest) ...[
              const SizedBox(height: 12),
              const Text('El paciente debe abrir «Activar acceso con invitación», ingresar su correo y código y crear su contraseña. Después pulsa «Buscar paciente activado».'),
            ],
          ]),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Clipboard.setData(
              ClipboardData(text: invite['code'] as String)),
            icon: const Icon(Icons.copy_outlined),
            label: const Text('Copiar código'),
          ),
          TextButton.icon(
            onPressed: () => Clipboard.setData(
              ClipboardData(text: activationLink)),
            icon: const Icon(Icons.link_outlined),
            label: const Text('Copiar enlace'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  // El correo se usa solo para localizar una cuenta YA activada y vinculada
  // a este laboratorio. No se toma por sí solo como evidencia de identidad.
  Future<void> _findRequestPatient() async {
    final lab = _labId;
    final email = _requestInviteEmail.text.trim().toLowerCase();
    if (lab == null || !email.contains('@') || email.length > 254) {
      throw const AuthFailure('Ingresa el correo del paciente para buscar su cuenta.');
    }
    final query = Uri(queryParameters:{
      'limit':'50', 'offset':'0', 'search':email,
    }).query;
    final found = await widget.api.silMainRequest('/labs/$lab/patients?$query');
    if (!mounted || lab != _labId) return;
    final matches = (found['patients'] as List? ?? [])
        .map((row) => Map<String,dynamic>.from(row as Map))
        .where((row) => (row['email'] as String?)?.toLowerCase() == email)
        .toList();
    if (matches.length != 1 || matches.single['id'] is! String) {
      setState(() {
        _requestPatient.clear();
        _requestPatientStatus =
            'Aún no encontramos una cuenta activa para ese correo en este laboratorio. '
            'Si es un paciente nuevo, verifica su identidad, entrega una invitación y conserva el PDF pendiente. '
            'Cuando termine la activación, vuelve a buscarlo aquí.';
        _requestIdentityChecked = false;
        _requestHumanChecked = false;
      });
      return;
    }
    setState(() {
      _requestPatient.text = matches.single['id'] as String;
      _requestPatientStatus =
          'Cuenta activada y vinculada. Coteja la identidad del PDF antes de crear la orden.';
      _requestIdentityChecked = false;
      _requestHumanChecked = false;
    });
  }

  Future<void> _chooseOrderPatient() async {
    final lab = _labId;
    if (lab == null || _busy) return;
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => SilPatientSearchDialog(
        api: widget.api,
        labId: lab,
        onExpired: widget.onExpired,
      ),
    );
    if (!mounted || _labId != lab || selected == null ||
        _requireUuid((selected['id'] as String?) ?? '') == null) return;
    setState(() => _manualPatient = selected);
  }

  Future<({bool proceed, String? siteId})> _chooseOrderSite(
    String lab, {String? preferredSite}
  ) async {
    final response = await widget.api.silMainRequest('/labs/$lab/sites');
    if (!mounted || _labId != lab) return (proceed: false, siteId: null);
    final sites = (response['sites'] as List? ?? []).cast<Map>();
    if (sites.isEmpty) {
      return (proceed: true, siteId: null);
    }
    if (sites.length == 1) {
      return (proceed: true, siteId: sites.single['id'] as String);
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('Selecciona la sede'),
        children: [
          for (final site in sites)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, site['id']),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                selected: site['id'] == preferredSite,
                title: Text(site['name'] as String),
                subtitle: Text(site['commune'] as String),
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancelar'),
          ),
        ],
      ),
    );
    return (proceed: selected != null && mounted && _labId == lab, siteId: selected);
  }

  void _orderNextStep(Map<String, dynamic>? order, String message) {
    _notice = '$message Continúa con muestras y resultados, o adjunta un informe autorizado.';
    final id = order?['id'];
    final lab = _labId;
    if (order == null || id is! String || order['orderNumber'] == null) return;
    final selected = order;
    _noticeAction = (label: 'Continuar con muestras y resultados', run: () {
      if (!mounted || _busy || _labId != lab) return;
      setState(() {
        _clinicalOrder = _workflowOrders.where((row) => row['id'] == id).firstOrNull ?? selected;
        _activeSection = _StationSection.clinical;
        _notice = null;
        _noticeAction = null;
      });
    });
  }

  void _openReportReview(String folio) {
    if (_busy || !_canReview) return;
    setState(() {
      _activeSection = _StationSection.review;
      _reviewSearch = folio;
      _reviewSearchInput.text = folio;
      _reviewSite = '';
      _setReviewSelection(null);
    });
    _execute(() async {
      await _loadOrders();
      await _loadReviewPage(offset: 0);
      if (mounted) setState(() {
        _notice = 'Informe $folio pendiente de revisión. Descarga y revisa el PDF antes de publicarlo.';
      });
    }, showNotice: false);
  }

  Future<void> _createOrder() async {
    final lab=_labId,patientId=_requireUuid((_manualPatient?['id'] as String?) ?? '');
    if(lab==null||patientId==null||_codes.isEmpty){
      throw const AuthFailure('Selecciona laboratorio, paciente y al menos un examen.');
    }
    final site = await _chooseOrderSite(lab);
    if (!site.proceed) return;
    final created=await widget.api.silMainRequest('/labs/$lab/orders',body:{
      'patientId':patientId,
      'examCodes':_codes.toList(),
      if (site.siteId != null) 'siteId': site.siteId,
    });
    if (mounted && _labId == lab) setState(() {
      _manualPatient = null;
      final order=created['order'];
      _orderNextStep(order is Map ? Map<String,dynamic>.from(order) : null,
        'Orden registrada correctamente.');
    });
    await _loadOrders();
  }

  Future<void> _pickPdf() async {
    final lab = _labId, order = _uploadOrderId;
    if (order == null) return;
    final selection=await openFile(acceptedTypeGroups:const [
      XTypeGroup(label:'Documento PDF',extensions:['pdf'],mimeTypes:['application/pdf']),
    ]);
    if(selection==null||!mounted||lab!=_labId||order!=_uploadOrderId)return;
    setState(() {
      _clearUploadDocument();
      _pdf = selection;
    });
  }

  Future<void> _pickMedicalRequest() async {
    final file=await openFile(acceptedTypeGroups:const [
      XTypeGroup(label:'Solicitud PDF',extensions:['pdf'],mimeTypes:['application/pdf']),
    ]);
    if (file == null || !mounted) return;
    setState(() {
      _medicalRequestFile = file;
      _pendingRequestId = null;
      _requestIdentitySuggestions = {};
      _requestPatient.clear();
      _requestInviteEmail.clear();
      _requestIdentityEvidence.clear();
      _requestPatientVerified = false;
      _requestPatientStatus = null;
      _requestPrescriber.clear();
      _requestDate.clear();
      _requestExams.clear();
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentityChecked = false;
      _requestHumanChecked = false;
    });
  }

  // Usar la fecha del documento cuando se lee; en caso contrario, sugerir
  // la fecha local actual sin ocultar la obligación del cotejo humano.
  String _todayLocalDate() => DateTime.now().toIso8601String().substring(0, 10);

  void _useMedicalSuggestions(Map<String,dynamic> preview){
    _requestPrescriber.text=preview['suggestedPrescriberName'] as String? ?? '';
    final suggestedDate=preview['suggestedRequestDate'] as String?;
    _requestDate.text=suggestedDate != null && suggestedDate.isNotEmpty
      ? suggestedDate : _todayLocalDate();
    _requestExams
      ..clear()
      ..addAll((preview['suggestedExams'] as List? ?? [])
        .whereType<Map>().map((entry)=>entry['code'])
        .whereType<String>()
        .where((code)=>_catalog.any((item)=>item.$1==code)).take(6));
    _requestIdentitySuggestions=preview['suggestedPatient'] is Map
      ?Map<String,dynamic>.from(preview['suggestedPatient'] as Map)
      :{};
    final suggestedEmail=_requestIdentitySuggestions['email'];
    if(_requestInviteEmail.text.trim().isEmpty&&suggestedEmail is String){
      _requestInviteEmail.text=suggestedEmail;
    }
    _requestPreview = Map<String, dynamic>.from(preview);
    _requestPreviewNotice=preview['state']=='text_ready'
      ? (preview['method']=='ocr'
          ? 'Sugerencias de OCR. Coteja cada campo con el PDF antes de aceptar.'
          : 'Datos sugeridos desde el PDF. Coteja identidad y prestaciones antes de aceptar.')
      : 'No se obtuvo texto utilizable. Si el PDF original es legible, completa y coteja los campos manualmente.';
    _requestIdentityChecked=false;
    _requestHumanChecked=false;
  }

  Future<void> _previewMedicalRequest() async {
    final lab=_labId,file=_medicalRequestFile;
    if(lab==null||file==null)throw const AuthFailure('Selecciona el PDF de la solicitud.');
    setState(() {
      _readingRequestPdf = true;
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentitySuggestions = {};
      _requestIdentityChecked = false;
      _requestHumanChecked = false;
    });
    try {
      final preview=await widget.api.silMainPreviewMedicalRequest(
        labId:lab,fileName:file.name,bytes:await file.readAsBytes());
      if(!mounted || lab != _labId || file != _medicalRequestFile)return;
      setState(()=>_useMedicalSuggestions(preview));
    } catch (_) {
      if (mounted && lab == _labId && file == _medicalRequestFile) {
        setState(() => _requestPreviewNotice =
          'No se pudo completar la lectura. Reintenta o revisa el PDF original.');
      }
      rethrow;
    } finally {
      if (mounted) setState(() => _readingRequestPdf = false);
    }
  }

  Future<void> _savePendingRequest() async {
    final lab=_labId,file=_medicalRequestFile;
    if(lab==null||file==null||_attachToExistingOrder){
      throw const AuthFailure('Selecciona una derivación PDF para guardar pendiente.');
    }
    if(_pendingRequestId!=null){
      throw const AuthFailure('Esta derivación ya está guardada como pendiente.');
    }
    final site = await _chooseOrderSite(lab);
    if (!site.proceed) return;
    final response=await widget.api.silMainSavePendingRequest(
      labId:lab,fileName:file.name,bytes:await file.readAsBytes(),
      siteId: site.siteId,
      patientEmail:_requestInviteEmail.text.trim().isEmpty
        ?null:_requestInviteEmail.text.trim());
    if(!mounted||lab!=_labId)return;
    final saved=Map<String,dynamic>.from(response['pending'] as Map);
    setState((){
      _pendingRequestId=saved['id'] as String;
      _useMedicalSuggestions(Map<String,dynamic>.from(saved['suggestions'] as Map)
        ..['state']=saved['extractionStatus']);
      _requestPatientStatus='Derivación guardada. Identifica al paciente, revisa los exámenes y confirma el cotejo para crear la orden.';
      _notice = 'Derivación guardada correctamente. Puedes continuar la recepción o retomarla más tarde.';
    });
    await _loadPendingRequests();
  }

  void _selectPendingRequest(String? id){
    if(_busy||id==null)return;
    final matches=_pendingRequests.where((row)=>row['id']==id).toList();
    if(matches.length!=1)return;
    final pending=matches.single;
    final suggestions=Map<String,dynamic>.from(
      pending['suggestions'] as Map? ?? {});
    setState((){
      _pendingRequestId=id;
      _medicalRequestFile=null;
      _requestInviteEmail.text=pending['patientEmail'] as String? ?? '';
      _requestIdentityEvidence.clear();
      _requestPatientVerified=false;
      _requestPatient.clear();
      _requestOrderId=null;
      _attachToExistingOrder=false;
      _useMedicalSuggestions(suggestions..['state']=pending['extractionStatus']);
      _requestPatientStatus='Derivación pendiente recuperada. '
        'Revisa el PDF original antes de crear la orden.';
    });
  }

  Future<void> _downloadPendingRequest() async {
    final lab=_labId,id=_pendingRequestId;
    if(lab==null||id==null){
      throw const AuthFailure('Selecciona una derivación pendiente.');
    }
    final bytes=await widget.api.silMainDownloadPendingRequest(
      labId:lab,pendingId:id);
    final original=XFile.fromData(bytes,
      name:'derivacion-pendiente-$id.pdf',mimeType:'application/pdf');
    await original.saveTo('derivacion-pendiente-$id.pdf');
  }

  static const _pendingClosureReasons = <(String,String)>[
    ('unreadable_document','Documento ilegible o incompleto'),
    ('duplicate_request','Solicitud duplicada'),
    ('incorrect_information','Información incorrecta'),
    ('patient_mismatch','No corresponde al paciente'),
    ('request_withdrawn','Solicitud retirada'),
    ('other','Otro motivo administrativo'),
  ];

  Future<void> _requestPendingClosure() async {
    final lab=_labId,id=_pendingRequestId;
    if(_busy||lab==null||id==null)return;
    final reason=await showDialog<String>(
      context:context,
      builder:(dialogContext)=>SimpleDialog(
        title:const Text('Motivo de cierre'),
        children:[
          const Padding(
            padding:EdgeInsets.fromLTRB(24,0,24,12),
            child:Text('Selecciona un motivo administrativo. '
              'No ingreses información clínica ni datos personales.'),
          ),
          for(final (code,label) in _pendingClosureReasons)
            SimpleDialogOption(
              onPressed:()=>Navigator.pop(dialogContext,code),
              child:Text(label),
            ),
          TextButton(
            onPressed:()=>Navigator.pop(dialogContext),
            child:const Text('Volver'),
          ),
        ],
      ),
    );
    if(!mounted||reason==null||lab!=_labId||id!=_pendingRequestId)return;
    final label=_pendingClosureReasons
      .firstWhere((item)=>item.$1==reason).$2;
    final confirmed=await showDialog<bool>(
      context:context,
      builder:(dialogContext)=>AlertDialog(
        title:const Text('¿Cerrar esta derivación pendiente?'),
        content:Text('Motivo: $label. La derivación saldrá de la lista '
          'de pendientes y no podrá convertirse en una orden. '
          'El PDF se conservará para trazabilidad interna.'),
        actions:[
          TextButton(
            onPressed:()=>Navigator.pop(dialogContext,false),
            child:const Text('Cancelar'),
          ),
          FilledButton(
            onPressed:()=>Navigator.pop(dialogContext,true),
            child:const Text('Confirmar cierre'),
          ),
        ],
      ),
    );
    if(confirmed!=true||!mounted||lab!=_labId||id!=_pendingRequestId)return;
    await _execute(()=>_cancelPendingRequest(lab,id,reason),showNotice:false);
  }

  Future<void> _cancelPendingRequest(
      String lab,String pendingId,String reason) async {
    await widget.api.silMainRequest(
      '/labs/$lab/medical-requests/pending/$pendingId/cancel',
      body:{'reason':reason},
    );
    if(!mounted||lab!=_labId)return;
    setState((){
      _pendingRequestId=null;
      _medicalRequestFile=null;
      _requestPatient.clear();
      _requestInviteEmail.clear();
      _requestIdentityEvidence.clear();
      _requestIdentitySuggestions={};
      _requestPatientVerified=false;
      _requestPatientStatus=null;
      _requestExams.clear();
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentityChecked=false;
      _requestHumanChecked=false;
      _requestPrescriber.clear();
      _requestDate.clear();
    });
    await _loadPendingRequests();
    if(mounted && lab==_labId){
      setState(()=>_notice='Derivación cerrada y registrada en auditoría. '
        'No se creó ninguna orden.');
    }
  }

  bool _validPastDate(String raw) {
    final value = raw.trim();
    final date = DateTime.tryParse(value);
    return date != null &&
        RegExp(r'^\d{4}-\d{2}-\d{2}
    final lab=_labId,id=_pendingRequestId;
    final patientId=_requireUuid(_requestPatient.text);
    final email=_requestInviteEmail.text.trim().toLowerCase();
    if(lab==null||id==null||patientId==null||!email.contains('@')||
        _requestExams.isEmpty||!_requestIdentityChecked||!_requestHumanChecked){
      throw const AuthFailure('Selecciona una cuenta activada, las prestaciones '
        'y confirma que cotejaste la identidad y el PDF original.');
    }
    final pending = _pendingRequests.where((row) => row['id'] == id).firstOrNull;
    final site = await _chooseOrderSite(lab, preferredSite: pending?['siteId'] as String?);
    if (!site.proceed) return;
    final completion=await widget.api.silMainRequest(
      '/labs/$lab/medical-requests/pending/$id/complete',body:{
        'patientId':patientId,'patientEmail':email,
        'examCodes':_requestExams.toList(),
        if (site.siteId != null) 'siteId': site.siteId,
        'prescriberName':_requestPrescriber.text.trim(),
        'requestDate':_requestDate.text.trim(),
        'patientIdentityConfirmed':true,'humanReviewConfirmed':true,
      });
    if(!mounted)return;
    final reference=(completion['request'] as Map?)?['documentReference'] as String?;
    setState((){
      final order=completion['order'];
      _orderNextStep(order is Map ? Map<String,dynamic>.from(order) : null,
        reference==null ? 'Orden y solicitud registradas correctamente.'
          : 'Orden creada. Identificador de solicitud: $reference.');
      _pendingRequestId=null;
      _medicalRequestFile=null;
      _requestPatient.clear();
      _requestInviteEmail.clear();
      _requestIdentityEvidence.clear();
      _requestIdentitySuggestions={};
      _requestPatientVerified=false;
      _requestPatientStatus=null;
      _requestExams.clear();
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentityChecked=false;
      _requestHumanChecked=false;
      _requestPrescriber.clear();
      _requestDate.clear();
    });
    await _loadPendingRequests();
    await _loadOrders();
  }

  Future<void> _attachMedicalRequest() async {
    if (_requestMissingFields.isNotEmpty) {
      throw AuthFailure(_requestMissingFields.join(' '));
    }
    final lab = _labId;
    final file = _medicalRequestFile;
    final orderId = _attachToExistingOrder ? _requestOrderId : null;
    final patientId = _attachToExistingOrder ? null : _requireUuid(_requestPatient.text);
    if (lab == null || file == null ||
        (_attachToExistingOrder ? orderId == null : patientId == null || _requestExams.isEmpty) ||
        !_requestIdentityChecked || !_requestHumanChecked) {
      throw const AuthFailure('Completa la orden o el paciente y las prestaciones. Confirma la identidad y la revisión del PDF.');
    }
    final site = orderId == null
        ? await _chooseOrderSite(lab)
        : (proceed: true, siteId: null as String?);
    if (!site.proceed) return;
    final attached=await widget.api.silMainAttachMedicalRequest(
      labId: lab, orderId: orderId, patientId: patientId, siteId: site.siteId, examCodes: _requestExams.toList(),
      fileName: file.name, bytes: await file.readAsBytes(),
      prescriberName: _requestPrescriber.text,
      requestDate: _requestDate.text.trim(),
    );
    if (!mounted) return;
    final reference=(attached['request'] as Map?)?['documentReference'] as String?;
    setState(() {
      final order=attached['order'];
      final message=reference==null
        ? 'Solicitud registrada correctamente.'
        : 'Solicitud registrada. Identificador: $reference.';
      if (orderId == null) {
        _orderNextStep(order is Map ? Map<String,dynamic>.from(order) : null, message);
      } else {
        _notice = message;
      }
      _medicalRequestFile = null;
      _requestOrderId = null;
      _requestPatient.clear();
      _requestInviteEmail.clear();
      _requestIdentityEvidence.clear();
      _requestPatientVerified = false;
      _requestPatientStatus = null;
      _requestExams.clear();
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentityChecked = false;
      _requestHumanChecked = false;
      _requestPrescriber.clear();
      _requestDate.clear();
    });
    await _loadOrders();
  }

  Future<void> _selectReportDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final first = DateTime(1900);
    final entered = DateTime.tryParse(_reportDate.text.trim());
    final date = await showDatePicker(
      context: context,
      initialDate: entered != null && !entered.isBefore(first) && !entered.isAfter(today)
          ? entered : today,
      firstDate: first,
      lastDate: today,
      confirmText: 'Usar fecha',
      cancelText: 'Cancelar',
    );
    if (date != null && mounted) {
      _reportDate.text = date.toIso8601String().split('T').first;
    }
  }

  Future<void> _attachReport() async {
    if (_reportMissingFields.isNotEmpty) {
      throw AuthFailure(_reportMissingFields.join(' '));
    }
    final lab=_labId,orderId=_uploadOrderId,file=_pdf;
    if(lab==null||orderId==null||file==null||
       !_externallyAuthorized||!_confirmedMatch){
      throw const AuthFailure('Selecciona orden y PDF, y confirma autorización y paciente.');
    }
    final order = _uploadChoices.where((row) => row['id'] == orderId).firstOrNull;
    final folio = order == null ? null : _folio(order);
    final date=DateTime.tryParse(_reportDate.text.trim());
    if(date==null||date.isAfter(DateTime.now())){
      throw const AuthFailure('Indica una fecha válida de autorización externa.');
    }
    await widget.api.silMainAttachReport(
      labId:lab,
      orderId:orderId,
      fileName:file.name,
      bytes:await file.readAsBytes(),
      authorizationReference:_reportReference.text,
      authorizedProfessionalName:_reportProfessional.text,
      externallyAuthorizedAt:date,
    );
    if(!mounted || lab != _labId) return;
    setState((){
      _selectUploadOrder(null);
      _uploadOrderResults.removeWhere((order) => order['id'] == orderId);
      _notice = 'Informe adjuntado correctamente. Quedó pendiente de revisión; aún no está publicado.';
      if (_canReview && folio != null) {
        _noticeAction = (label: 'Continuar a revisión interna', run: () {
          if (mounted && _labId == lab) _openReportReview(folio);
        });
      } else if (!_canReview) {
        _notice = 'Informe adjuntado correctamente. Un operador con permiso de revisión debe continuar.';
      }
    });
    await _loadOrders();
    if (mounted && lab == _labId && _uploadSearchLoaded) {
      await _searchUploadOrders(offset: _uploadOffset);
    }
  }

  Future<void> _downloadReportForReview() async {
    final lab=_labId,orderId=_reviewOrderId;
    if(lab==null||orderId==null){
      throw const AuthFailure('Selecciona un informe pendiente.');
    }
    final bytes=await widget.api.silMainDownloadReportForReview(
      labId:lab,orderId:orderId,
    );
    final pdf=XFile.fromData(bytes,
      name:'informe-pendiente-$orderId.pdf',mimeType:'application/pdf');
    await pdf.saveTo('informe-pendiente-$orderId.pdf');
    if(mounted)setState(()=>_reviewPdfDownloaded=true);
  }

  Future<void> _publishReport() async {
    final lab=_labId,orderId=_reviewOrderId;
    if(lab==null||orderId==null||
       !_reviewPdfDownloaded||!_reviewConfirmed){
      throw const AuthFailure('Selecciona el informe y confirma la revisión del informe.');
    }
    final response=await widget.api.silMainRequest(
      '/labs/$lab/orders/$orderId/report/publish',
      body:{'operatorReviewConfirmed':true},
    );
    if(mounted)setState((){
      _reviewOrderId=null;
      _reviewSelectedOrder=null;
      _reviewConfirmed=false;
      _reviewPdfDownloaded=false;
    });
    final message = switch (response['notification']) {
      'pending' => 'Informe publicado. Aviso de correo en cola; consulta el estado en el historial de la orden.',
      'accepted' => 'Informe publicado. El servidor de correo aceptó el aviso.',
      'failed' => 'Informe publicado. No se pudo confirmar el envío del aviso.',
      _ => 'Informe publicado en el portal del paciente.',
    };
    if (mounted && _labId == lab) {
      setState(() => _notice = message);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
    await _loadOrders();
    await _loadReviewPage(offset: _reviewOffset);
  }

  Widget _section(String title,String detail,IconData icon,List<Widget> children){
    return Card(
      clipBehavior:Clip.antiAlias,
      child:Padding(
        padding:const EdgeInsets.all(18),
        child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Row(children:[
            Container(
              padding:const EdgeInsets.all(9),
              decoration:BoxDecoration(
                color:ColoresVitalia.azulSuave,
                borderRadius:BorderRadius.circular(11),
              ),
              child:Icon(icon,color:ColoresVitalia.azul,size:22),
            ),
            const SizedBox(width:11),
            Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Semantics(
                header: true,
                child: Text(title,style:const TextStyle(fontSize:18,fontWeight:FontWeight.w800)),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height:5),
                Text(detail,style:const TextStyle(
                color:ColoresVitalia.textoSecundario,fontSize:14,height:1.4,
                )),
              ],
            ])),
          ]),
          const SizedBox(height:20),
          ...children,
        ]),
      ),
    );
  }

  Widget _field(TextEditingController ctrl,String label,{
    String? hint,int lines=1,String? identifier,ValueChanged<String>? onChanged,
    VoidCallback? onSearch,
  })=>Padding(
    padding:const EdgeInsets.only(bottom:11),
    child:Semantics(
      identifier:identifier,
      child:TextField(
        controller:ctrl,
        onChanged:onChanged,
        textInputAction:onSearch == null ? null : TextInputAction.search,
        onSubmitted:onSearch == null ? null : (_) => onSearch(),
        maxLines:lines,
        enabled:!_busy,
        decoration:InputDecoration(
          labelText:label,
          hintText:hint,
          border:const OutlineInputBorder(),
          isDense:true,
        ),
      ),
    ),
  );

  String _folio(Map<String,dynamic> order) =>
      'VH-${order['orderNumber'].toString().padLeft(6,'0')}';

  String _orderLabel(Map<String,dynamic> order) =>
      '${_folio(order)} · ${_status(order['status'])}';

  String _status(dynamic value)=>switch(value){
    'registered'=>'Orden registrada',
    'report_attached'=>'PDF en revisión',
    'report_published'=>'Informe publicado',
    _=>'Estado pendiente',
  };

  Widget _orderStatusLabel(dynamic status) {
    final (background, foreground) = switch (status) {
      'report_attached' => (const Color(0xFFFFF0D5), const Color(0xFF75430C)),
      'report_published' => (const Color(0xFFDFEFE8), const Color(0xFF145341)),
      _ => (ColoresVitalia.azulSuave, ColoresVitalia.azulActivo),
    };
    return DecoratedBox(
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(6)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(_status(status), style: TextStyle(
          fontSize: 12, color: foreground, fontWeight: FontWeight.w600,
        )),
      ),
    );
  }

  Widget _orderFilters() {
    void search() => _execute(
      () => _loadOrderPage(offset: 0, search: _orderSearch.text.trim()),
      showNotice: false,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _field(_orderSearch, 'Folio, nombre o correo del paciente',
          identifier: 'sil-order-search', onSearch: search),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : search,
              icon: const Icon(Icons.search),
              label: const Text('Buscar órdenes'),
            ),
            if (_activeOrderSearch.isNotEmpty || _orderStatus.isNotEmpty || _orderSite.isNotEmpty)
              TextButton(
                onPressed: _busy ? null : () {
                  _orderSearch.clear();
                  setState(() => _orderSite = '');
                  _execute(() => _loadOrderPage(offset: 0, search: '', status: ''), showNotice: false);
                },
                child: const Text('Limpiar filtros'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: DropdownButtonFormField<String>(
                key: ValueKey((_labId, _orderStatus)),
                initialValue: _orderStatus,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Estado de la orden'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('Todos los estados')),
                  for (final status in ['registered', 'report_attached', 'report_published'])
                    DropdownMenuItem(value: status, child: Text(_status(status))),
                ],
                onChanged: _busy ? null : (value) => _execute(
                  () => _loadOrderPage(offset: 0, status: value, search: _orderSearch.text.trim()),
                  showNotice: false,
                ),
              ),
            ),
            if (_operatorSites.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: _siteFilter(_orderSite, (value) {
                  setState(() => _orderSite = value);
                  search();
                }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _orderRow(Map<String, dynamic> order) => SilWorkbenchRow(
    icon: Icons.description_outlined,
    primary: Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(_folio(order), style: const TextStyle(fontWeight: FontWeight.w800)),
        _orderStatusLabel(order['status']),
      ],
    ),
    secondary: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (order['patientName'] case final String name) Text(name),
        Text([order['siteName'], for (final code in (order['examCodes'] as List? ?? []).whereType<String>())
          _catalog.where((item) => item.$1 == code).firstOrNull?.$2 ?? code]
            .whereType<String>().join(' · '),
          style: const TextStyle(color: ColoresVitalia.textoSecundario)),
      ],
    ),
    action: Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        TextButton(
          onPressed: _busy ? null : () => setState(() {
            _clinicalOrder = order;
            _activeSection = _StationSection.clinical;
          }),
          child: Text('Abrir ${_folio(order)}'),
        ),
        if (_canReview && _isReviewable(order))
          TextButton(
            onPressed: _busy ? null : () {
              setState(() {
                _setReviewSelection(order);
                _activeSection = _StationSection.review;
              });
              _execute(() => _loadReviewPage(offset: 0), showNotice: false);
            },
            child: const Text('Revisar informe'),
          ),
      ],
    ),
  );

  Widget _ordersPanel({bool recent = false}){
    final list = recent ? _orders.take(3) : _orderPage;
    return _section(
      recent ? 'Órdenes recientes' : 'Órdenes del laboratorio',
      '',
      Icons.assignment_outlined,
      [
        if (!recent) ...[
          if (_ordersPatient case final patient?)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: InputChip(
                label: Text(_patientName(patient)),
                onDeleted: _busy ? null : () => _showPatientOrders(null),
              ),
            ),
          _orderFilters(),
          const SizedBox(height: 12),
        ],
        if (!recent && (_orderOffset > 0 || _moreOrders))
          Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            OutlinedButton(
              onPressed: _busy || _orderOffset == 0 ? null : () => _execute(
                () => _loadOrderPage(offset: _orderOffset - _orderPageSize),
                showNotice: false,
              ),
              child: const Text('Órdenes anteriores'),
            ),
            Text('Página ${_orderOffset ~/ _orderPageSize + 1}'),
            OutlinedButton(
              onPressed: _busy || !_moreOrders || _orderOffset >= 10000 ? null : () => _execute(
                () => _loadOrderPage(offset: _orderOffset + _orderPageSize),
                showNotice: false,
              ),
              child: const Text('Órdenes siguientes'),
            ),
          ]),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: OperatorNextStep(
              icon: Icons.assignment_outlined,
              title: 'No hay órdenes para mostrar',
              message: recent
                  ? 'Todavía no aparecen órdenes recientes en este laboratorio. Al completar una solicitud, podrás consultarla aquí.'
                  : 'No hay órdenes que coincidan con los filtros. Prueba otra búsqueda o comienza recibiendo una solicitud médica.',
              action: OutlinedButton.icon(
                onPressed: _busy ? null : () => _openSection(_StationSection.requests),
                icon: const Icon(Icons.note_add_outlined),
                label: const Text('Recibir una solicitud'),
              ),
            ),
          )
        else
          for (final order in list) _orderRow(order),
        if (!recent)
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _execute(_loadLabs, showNotice: false),
            icon: const Icon(Icons.refresh),
            label: const Text('Actualizar estación'),
          ),
      ],
    );
  }

  Future<void> _adminEditor({
    required String title,
    required String label,
    required String submitLabel,
    required TextEditingController controller,
    required Future<void> Function() submit,
    String? instruction,
    TextInputType? keyboardType,
  }) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (instruction != null) ...[
                Text(instruction),
                const SizedBox(height: 14),
              ],
              TextField(
                autofocus: true,
                controller: controller,
                keyboardType: keyboardType,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(labelText: label),
                onSubmitted: (_) => Navigator.of(dialogContext).pop(true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(submitLabel),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (accepted == true) await _execute(submit);
  }

  Widget _laboratoryDirectory() {
    final active = _labs.where((lab) => lab['active'] == true).length;
    final selected = _labs.where((lab) => lab['id'] == _labId).firstOrNull;
    final selectedName = selected?['displayName'] as String? ?? 'Sin laboratorio';
    final labList = SilWorkspaceSurface(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Laboratorios registrados',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  _labs.length.toString() + ' en total',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: ColoresVitalia.textoSecundario,
                  ),
                ),
              ],
            ),
          ),
          if (_labs.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(_busy
                  ? 'Cargando laboratorios…'
                  : 'Registra un laboratorio para comenzar.'),
            ),
          for (final lab in _labs) ...[
            const Divider(height: 1),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20, vertical: 12),
              leading: DecoratedBox(
                decoration: BoxDecoration(
                  color: ColoresVitalia.azulSuave,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Icon(Icons.apartment_outlined,
                      color: ColoresVitalia.azul),
                ),
              ),
              selected: lab['id'] == _labId,
              selectedTileColor: ColoresVitalia.azulSuave,
              title: Text(
                lab['displayName'] as String,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(lab['active'] == true
                  ? 'Laboratorio activo'
                  : 'Laboratorio inactivo'),
              trailing: lab['id'] == _labId
                  ? const Tooltip(
                      message: 'Laboratorio seleccionado',
                      child: Icon(Icons.check_circle,
                          color: ColoresVitalia.verde),
                    )
                  : const Icon(Icons.chevron_right),
              onTap: _busy || lab['id'] == _labId
                  ? null
                  : () => _selectLab(lab['id'] as String),
            ),
          ],
        ],
      ),
    );
    final shortcuts = SilWorkspaceSurface(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Accesos de administración',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          Text('Laboratorio seleccionado: ' + selectedName,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: ColoresVitalia.textoSecundario)),
          const SizedBox(height: 16),
          SilAdminQuickAction(
            icon: Icons.location_on_outlined,
            title: 'Administrar sedes',
            description: 'Ubicaciones y datos de contacto',
            onTap: _labId == null || _busy ? null
                : () => setState(() => _adminSection = _AdminSection.sites),
          ),
          const SizedBox(height: 10),
          SilAdminQuickAction(
            icon: Icons.people_alt_outlined,
            title: 'Gestionar operadores',
            description: 'Cuentas, permisos y sedes asignadas',
            onTap: _labId == null || _busy ? null
                : () => setState(() => _adminSection = _AdminSection.operators),
          ),
          const SizedBox(height: 10),
          SilAdminQuickAction(
            icon: Icons.insights_outlined,
            title: 'Revisar actividad',
            description: 'Monitoreo y auditoría administrativa',
            onTap: _labId == null || _busy ? null
                : () => setState(() => _adminSection = _AdminSection.activity),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          title: 'Administración de laboratorios',
          description: 'Selecciona una institución para gestionar sus sedes y personal.',
          actions: [
            FilledButton.icon(
              onPressed: _busy ? null : () => _adminEditor(
                title: 'Registrar laboratorio',
                label: 'Nombre del laboratorio',
                submitLabel: 'Registrar laboratorio',
                controller: _name,
                submit: _createLab,
              ),
              icon: const Icon(Icons.add_business_outlined),
              label: const Text('Registrar laboratorio'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        SilAdminMetrics(metrics: [
          SilAdminMetric(label: 'Laboratorios', value: _labs.length.toString(),
              icon: Icons.business_outlined, detail: 'Instituciones registradas'),
          SilAdminMetric(label: 'Activos', value: active.toString(),
              icon: Icons.verified_outlined, detail: 'Disponibles para operar'),
          SilAdminMetric(label: 'Operadores activos',
              value: _labId == null || !_staffLoaded ? '—' :
                _labStaff.where((member) => member['active'] == true).length.toString(),
              icon: Icons.badge_outlined, detail: 'En el laboratorio seleccionado'),
        ]),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, dimensions) {
            if (dimensions.maxWidth < 960) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  labList,
                  const SizedBox(height: 14),
                  shortcuts,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: labList),
                const SizedBox(width: 18),
                SizedBox(width: 330, child: shortcuts),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _staffRow(Map<String, dynamic> member, {required bool wide}) {
    final active = member['active'] == true;
    final canReview = member['canReviewReports'] == true;
    final email = Text(
      member['email'] as String,
      style: const TextStyle(fontWeight: FontWeight.w700),
    );
    final accountState = SilWorkspaceStatus(
      label: active ? 'Activa' : 'Desactivada',
      positive: active,
    );
    final reviewState = SilWorkspaceStatus(
      label: active && canReview ? 'Autorizada' : 'Sin autorización',
      positive: active && canReview,
    );
    final accessAction = PopupMenuButton<bool>(
      tooltip: 'Administrar acceso al laboratorio',
      enabled: !_busy,
      onSelected: (enabled) => _confirmStaffMembership(
        member['accountId'] as String,
        member['email'] as String,
        enabled,
      ),
      itemBuilder: (_) => [
        PopupMenuItem<bool>(
          value: !active,
          child: Text(active ? 'Suspender acceso' : 'Reactivar acceso'),
        ),
      ],
      icon: const Icon(Icons.more_horiz),
    );
    final siteMode = member['siteAccessMode'] == 'selected';
    final siteCount = (member['siteIds'] as List? ?? []).length;
    final siteLabel = Text(siteMode
        ? '$siteCount sedes autorizadas' : 'Todas las sedes',
      style: Theme.of(context).textTheme.bodySmall);
    final sitesAction = OutlinedButton.icon(
      onPressed: _busy ? null : () => _manageOperator(member: member),
      icon: const Icon(Icons.location_on_outlined),
      label: const Text('Asignar sedes'),
    );
    final action = OutlinedButton.icon(
      onPressed: _busy || !active
          ? null
          : () => _setReviewPermission(
              member['accountId'] as String,
              member['email'] as String,
              !canReview,
            ),
      icon: Icon(
        canReview
            ? Icons.remove_moderator_outlined
            : Icons.verified_user_outlined,
      ),
      label: Text(
        canReview ? 'Retirar permiso de revisión' : 'Autorizar revisión',
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: wide
          ? Row(
              children: [
                Expanded(flex: 4, child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [email,const SizedBox(height: 4),siteLabel],
                )),
                Expanded(
                  flex: 2,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: accountState,
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: reviewState,
                  ),
                ),
                Flexible(
                  flex: 4,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      runSpacing: 4,
                      children: [sitesAction, action, accessAction],
                    ),
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                email,
                const SizedBox(height: 4),
                siteLabel,
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    accountState,
                    SilWorkspaceStatus(
                      label: active && canReview
                          ? 'Revisión autorizada'
                          : 'Sin permiso de revisión',
                      positive: active && canReview,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [sitesAction, action, accessAction],
                ),
              ],
            ),
    );
  }

  String _adminHistoryLabel(String value) => switch (value) {
    'pending' => 'Pendiente',
    'activated' => 'Activada',
    'revoked' => 'Revocada',
    'expired' => 'Vencida',
    'laboratory_created' => 'Laboratorio creado',
    'operator_invited' => 'Operador invitado',
    'operator_activated' => 'Operador activado',
    'operator_invitation_revoked' => 'Invitación de operador revocada',
    'site_created' => 'Sede creada',
    'site_updated' => 'Sede actualizada',
    'site_activated' => 'Sede activada',
    'site_deactivated' => 'Sede desactivada',
    'staff_granted' => 'Operador vinculado',
    'operator_review_permission_changed' => 'Permiso de revisión modificado',
    'operator_membership_disabled' => 'Operador suspendido',
    'operator_membership_enabled' => 'Operador reactivado',
    'operator_sites_changed' => 'Sedes asignadas al operador',
    _ => value,
  };

  Future<void> _showAdminHistory({required bool invitations}) async {
    final lab = _labId;
    if (lab == null) return;
    final endpoint = invitations ? 'operator-invitations' : 'administrative-audit';
    final collection = invitations ? 'invitations' : 'events';
    const size = 20;
    var offset = 0;
    var action = '';
    var actor = '';
    var days = 0;
    var actorDraft = '';
    var resetCount = 0;
    final auditActions = <String>['laboratory_created','operator_invited','operator_activated','staff_granted','operator_review_permission_changed','operator_membership_disabled','operator_membership_enabled','operator_invitation_revoked','site_created','site_updated','site_activated','site_deactivated','operator_sites_changed'];

    Future<Map<String, dynamic>> load() {
      final query = Uri(queryParameters: {
        'limit': '$size', 'offset': '$offset',
        if (!invitations && action.isNotEmpty) 'action': action,
        if (!invitations && actor.isNotEmpty) 'actor': actor,
        if (!invitations && days > 0) 'days': '$days',
      }).query;
      return widget.api.silMainRequest('/labs/$lab/$endpoint?$query');
    }

    var page = load();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(invitations ? 'Invitaciones de operadores' : 'Auditoría administrativa'),
          scrollable: true,
          content: SizedBox(
            width: invitations ? 630 : 850,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!invitations) ...[
                  const Text('Consulta los cambios administrativos del laboratorio. Los filtros se aplican a todo el historial.'),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 12, runSpacing: 10,
                    children: [
                      SizedBox(width: 310, child: DropdownButtonFormField<String>(
                        key: ValueKey(('audit-action', resetCount)),
                        initialValue: action,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Tipo de evento'),
                        items: [
                          const DropdownMenuItem(value: '', child: Text('Todos los eventos')),
                          for (final code in auditActions)
                            DropdownMenuItem(value: code, child: Text(_adminHistoryLabel(code),
                              overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (value) => update(() {
                          action = value ?? ''; offset = 0; page = load();
                        }),
                      )),
                      SizedBox(width: 190, child: DropdownButtonFormField<int>(
                        key: ValueKey(('audit-days', resetCount)),
                        initialValue: days,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Período'),
                        items: const [
                          DropdownMenuItem(value: 0, child: Text('Todo el historial')),
                          DropdownMenuItem(value: 7, child: Text('Últimos 7 días')),
                          DropdownMenuItem(value: 30, child: Text('Últimos 30 días')),
                          DropdownMenuItem(value: 90, child: Text('Últimos 90 días')),
                        ],
                        onChanged: (value) => update(() {
                          days = value ?? 0; offset = 0; page = load();
                        }),
                      )),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    key: ValueKey(('audit-actor', resetCount)),
                    initialValue: actorDraft,
                    maxLength: 254,
                    decoration: const InputDecoration(labelText: 'Correo del responsable',
                      prefixIcon: Icon(Icons.search), counterText: ''),
                    onChanged: (value) => actorDraft = value,
                    onFieldSubmitted: (_) => update(() {
                      actor = actorDraft.trim(); offset = 0; page = load();
                    }),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.tonalIcon(
                      onPressed: () => update(() {
                        actor = actorDraft.trim(); offset = 0; page = load();
                      }),
                      icon: const Icon(Icons.search),
                      label: const Text('Buscar eventos'),
                    ),
                    TextButton(
                      onPressed: () => update(() {
                        actor = ''; actorDraft = ''; action = ''; days = 0;
                        resetCount++; offset = 0; page = load();
                      }),
                      child: const Text('Restablecer filtros'),
                    ),
                  ]),
                  const Divider(height: 28),
                ],
                FutureBuilder<Map<String, dynamic>>(
              future: page,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator(semanticsLabel: 'Cargando historial');
                }
                if (snapshot.hasError) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(switch (snapshot.error) {
                        AuthFailure(:final message) => message,
                        _ => 'No se pudo completar la operación.',
                      }),
                      TextButton(
                        onPressed: () => update(() => page = load()),
                        child: const Text('Actualizar historial'),
                      ),
                    ],
                  );
                }
                final data = snapshot.data!;
                final rows = (data[collection] as List).cast<Map>();
                String date(Object? value) {
                  final parsed = DateTime.tryParse(value?.toString() ?? '');
                  if (parsed == null) return '—';
                  final local = parsed.toLocal();
                  String two(int value) => value.toString().padLeft(2, '0');
                  return '${two(local.day)}/${two(local.month)}/${local.year}'
                      ' · ${two(local.hour)}:${two(local.minute)}';
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          '${rows.length} registros · Página ${offset ~/ size + 1}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    ),
                    if (rows.isEmpty) Text(invitations
                        ? 'No hay registros en esta página.'
                        : 'No hay eventos que coincidan con los filtros.'),
                    for (final row in rows)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          leading: CircleAvatar(
                            backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                            child: Icon(
                              invitations ? Icons.mark_email_read_outlined
                                  : Icons.history_toggle_off_outlined,
                              color: Theme.of(context).colorScheme.onPrimaryContainer,
                            ),
                          ),
                          title: Text(invitations
                              ? row['email'] as String
                              : _adminHistoryLabel(row['action'] as String),
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 5),
                              if (invitations)
                                Text('${_adminHistoryLabel(row['status'] as String)}'
                                    ' · Vence ${date(row['expiresAt'])}')
                              else ...[
                                Text('Responsable: ${row['actorEmail'] ?? '—'}'),
                                const SizedBox(height: 3),
                                Text('Fecha: ${date(row['createdAt'])}'),
                                if (row['targetLabel'] is String) ...[
                                  const SizedBox(height: 4),
                                  Text("${row['targetKind'] == 'site' ? 'Sede' : 'Operador'}: ${row['targetLabel']}"),
                                ],
                                if (row['reviewEnabled'] is bool)
                                  Text(row['reviewEnabled'] == true
                                    ? 'Revisión y publicación habilitadas'
                                    : 'Revisión y publicación deshabilitadas'),
                              ],
                            ],
                          ),
                          trailing: invitations && row['status'] == 'pending'
                            ? TextButton(
                                onPressed: () async {
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (confirmationContext) => AlertDialog(
                                      title: const Text('Revocar invitación'),
                                      content: Text(
                                        'El código de ${row['email']} dejará de funcionar.',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(confirmationContext, false),
                                          child: const Text('Cancelar'),
                                        ),
                                        FilledButton(
                                          onPressed: () => Navigator.pop(confirmationContext, true),
                                          child: const Text('Revocar'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true || !context.mounted) return;
                                  update(() {
                                    page = widget.api.silMainRequest(
                                      '/labs/$lab/operator-invitations/revoke',
                                      body: {'invitationId': row['id']},
                                    ).then((_) => load());
                                  });
                                },
                                child: const Text('Revocar'),
                              )
                            : null,
                        ),
                      ),
                    if (offset > 0 || data['hasMore'] == true)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: offset == 0 ? null : () => update(() {
                              offset -= size;
                              page = load();
                            }),
                            child: const Text('Anterior'),
                          ),
                          TextButton(
                            onPressed: data['hasMore'] != true || offset >= 10000
                                ? null : () => update(() {
                                  offset += size;
                                  page = load();
                                }),
                            child: const Text('Siguiente'),
                          ),
                        ],
                      ),
                  ],
                );
              },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _staffDirectory() {
    final active = _labStaff.where((member) => member['active'] == true).length;
    final reviewers = _labStaff.where((member) =>
        member['active'] == true && member['canReviewReports'] == true).length;
    final limited = _labStaff.where((member) =>
        member['active'] == true && member['siteAccessMode'] == 'selected').length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          title: 'Directorio de operadores',
          description: 'Administra el acceso del personal y sus sedes autorizadas.',
          actions: [
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _showAdminHistory(invitations: true),
              icon: const Icon(Icons.mail_outline),
              label: const Text('Ver invitaciones'),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _manageOperator(),
              icon: const Icon(Icons.person_add_alt_1_outlined),
              label: const Text('Agregar operador'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SilWorkspaceSurface(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: LayoutBuilder(builder: (context, bounds) {
            final label = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Laboratorio', style:
                  Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: ColoresVitalia.textoSecundario)),
                const SizedBox(height: 4),
                _labSelector(),
              ],
            );
            final refresh = OutlinedButton.icon(
              onPressed: _busy ? null :
                  () => _execute(_loadStaff, showNotice: false),
              icon: const Icon(Icons.refresh),
              label: const Text('Actualizar operadores'),
            );
            if (bounds.maxWidth < 630) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  label,
                  const SizedBox(height: 12),
                  Align(alignment: Alignment.centerLeft, child: refresh),
                ],
              );
            }
            return Row(children: [
              Expanded(child: label),
              const SizedBox(width: 12),
              refresh,
            ]);
          }),
        ),
        const SizedBox(height: 16),
        SilAdminMetrics(metrics: [
          SilAdminMetric(label: 'Operadores asociados',
            value: _staffLoaded ? _labStaff.length.toString() : '—',
            icon: Icons.groups_outlined, detail: 'Cuentas vinculadas'),
          SilAdminMetric(label: 'Con acceso activo',
            value: _staffLoaded ? active.toString() : '—',
            icon: Icons.verified_user_outlined, detail: 'Habilitados para trabajar'),
          SilAdminMetric(label: 'Asignados a sedes',
            value: _staffLoaded ? limited.toString() : '—',
            icon: Icons.hub_outlined, detail: 'Con alcance restringido'),
        ]),
        const SizedBox(height: 16),
        SilWorkspaceSurface(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 840 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 17;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Personal del laboratorio',
                          style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        Text(
                          _staffLoaded
                              ? active.toString() + ' activos · ' +
                                  reviewers.toString() + ' autorizados para revisar'
                              : 'Consulta el estado del equipo',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: ColoresVitalia.textoSecundario),
                        ),
                      ],
                    ),
                  ),
                  if (_labStaff.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(!_staffLoaded
                          ? (_busy ? 'Cargando operadores…'
                              : 'Actualiza para consultar el personal.')
                          : 'Todavía no hay operadores vinculados a este laboratorio.'),
                    ),
                  if (_labStaff.isNotEmpty && wide)
                    ColoredBox(
                      color: ColoresVitalia.fondoAzul,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: DefaultTextStyle.merge(
                          style: const TextStyle(fontWeight: FontWeight.w700),
                          child: const Row(
                            children: [
                              Expanded(flex: 4, child: Text('Cuenta')),
                              Expanded(flex: 2, child: Text('Estado')),
                              Expanded(flex: 3, child: Text('Revisión de informes')),
                              Expanded(
                                flex: 4,
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: Text('Permisos'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  for (final (index, member) in _labStaff.indexed) ...[
                    if (index > 0 || wide) const Divider(height: 1),
                    _staffRow(member, wide: wide),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  bool _validAdmissionEmail(String email) =>
      email.length <= 254 && RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email);

  Widget _identityMethod(bool existing, ValueChanged<bool> onChanged) =>
      DropdownButtonFormField<bool>(
        initialValue: existing, isExpanded: true,
        decoration: const InputDecoration(labelText: 'Método de verificación'),
        items: const [
          DropdownMenuItem(value: false, child: Text('Documento de identidad revisado presencialmente')),
          DropdownMenuItem(value: true, child: Text('Registro interno de verificación')),
        ],
        onChanged: _busy ? null : (value) => onChanged(value ?? false),
      );

  Future<void> _redeemPatientLink() async {
    final lab = _labId;
    if (lab == null) return;
    var code = '';
    var reference = '';
    var existing = false;
    var confirmed = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Vincular cuenta existente'),
          scrollable: true,
          content: SizedBox(
            width: 480,
            child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('1. Pide al paciente iniciar sesión y abrir Mi cuenta → Vincular mi cuenta → Generar código.'),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (value) => update(() { code = value.trim(); confirmed = false; }),
                  autocorrect: false, enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'Código de vinculación',
                    helperText: 'Código del portal, válido durante 15 minutos.', helperMaxLines: 2),
                ),
                const SizedBox(height: 16),
                const Text('2. Comprueba la identidad de la persona.'),
                const SizedBox(height: 8),
                _identityMethod(existing, (value) => update(() {
                  existing = value; confirmed = false; reference = '';
                })),
                const SizedBox(height: 10),
                if (existing)
                  TextFormField(key: const ValueKey('link-external-record'),
                    initialValue: reference, maxLength: 150,
                    onChanged: (value) => update(() { reference = value.trim(); confirmed = false; }),
                    decoration: const InputDecoration(labelText: 'Folio del registro interno',
                      helperText: 'Solo si ya existe. No ingreses RUT ni datos clínicos.', helperMaxLines: 2),
                  )
                else
                  const Text('Vitalia genera el folio de vinculación automáticamente.'),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero, value: confirmed,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Confirmo que verifiqué la identidad.'),
                  subtitle: const Text('El correo o el código por sí solos no acreditan identidad.'),
                  onChanged: (value) => update(() => confirmed = value ?? false),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancelar')),
            FilledButton(
              onPressed: !confirmed || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(code) ||
                  (existing && (reference.length < 6 || reference.length > 150))
                  ? null : () => Navigator.pop(dialogContext, true),
              child: const Text('Vincular cuenta'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || accepted != true || _labId != lab) return;
    await _execute(() async {
      Map<String,dynamic> result;
      try {
        result = await widget.api.silMainRequest('/labs/$lab/patient-link-code', body: {
          'code': code, 'identityConfirmed': true,
          if (existing) 'identityReference': reference
          else 'identityMethod': 'in_person_document',
        });
      } on AuthFailure catch (error) {
        if (error.status == 404) {
          throw const AuthFailure('El código venció, se utilizó o no es válido. Solicita uno nuevo al paciente.');
        }
        if (error.status == 409) {
          throw const AuthFailure('La cuenta ya está vinculada o cambió de estado. Revisa el directorio.');
        }
        rethrow;
      }
      await _loadPatients(offset: 0);
      if (mounted && _labId == lab) {
        setState(() => _notice = 'Cuenta vinculada correctamente. Registro: ${result['identityReference'] ?? reference}');
      }
    }, showNotice: false);
  }

  Future<void> _checkPatientActivation() async {
    final lab = _labId;
    final email = _invitedPatientEmail.text.trim().toLowerCase();
    if (lab == null || !_validAdmissionEmail(email)) {
      throw const AuthFailure('Ingresa un correo electrónico válido.');
    }
    final query = Uri(queryParameters: {'email': email}).query;
    final data = await widget.api.silMainRequest('/labs/$lab/patient-invitations/status?$query');
    if (!mounted || lab != _labId || _invitedPatientEmail.text.trim().toLowerCase() != email) return;
    final expires = DateTime.tryParse(data['expiresAt']?.toString() ?? '')?.toLocal();
    final expiryText = expires == null ? '' : ' Vence el ${expires.day}/${expires.month}/${expires.year}.';
    setState(() => _patientInviteStatus = switch (data['status']) {
      'active' => 'Cuenta activa y vinculada. Ya puedes registrar una orden.',
      'pending' => 'Invitación pendiente de activación.$expiryText',
      'expired' => 'Invitación vencida. Verifica la identidad y emite otra.',
      'used' => 'Invitación utilizada, pero la cuenta no está activa en este laboratorio.',
      _ => 'No hay invitación registrada en este laboratorio. Si ya tiene cuenta, utiliza Vincular cuenta existente.',
    });
    if (data['status'] == 'active') await _loadPatients(offset: 0, search: email);
  }

  Widget _patientLink() => _section(
    'Nueva admisión',
    'Para personas sin cuenta. No necesitas una orden médica; la persona activará su acceso y creará su contraseña.',
    Icons.person_add_alt_1_outlined, [
      if (_preadmissionEnabled) ...[
        FilledButton.tonalIcon(
          onPressed: _busy ? null : _openPreadmissions,
          icon: const Icon(Icons.contact_page_outlined),
          label: const Text('Registrar ficha antes de la activación'),
        ),
        const SizedBox(height: 12),
      ],
      _field(_invitedPatientEmail, 'Correo electrónico del paciente',
          onChanged: (_) => setState(() {
            _verifiedPatient = false;
            _patientInviteStatus = null;
          })),
      _identityMethod(_useAdmissionRecord, (value) => setState(() {
        _useAdmissionRecord = value; _verifiedPatient = false; _evidence.clear();
      })),
      const SizedBox(height: 10),
      if (_useAdmissionRecord)
        _field(_evidence, 'Folio del registro interno',
          onChanged: (_) => setState(() => _verifiedPatient = false))
      else
        const Text('Vitalia generará el folio de admisión automáticamente al confirmar la identidad.'),
      const SizedBox(height: 8),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: _verifiedPatient,
        onChanged: _busy ? null : (value) =>
          setState(() => _verifiedPatient = value ?? false),
        title: const Text('Confirmo que verifiqué la identidad.'),
        subtitle: Text(_useAdmissionRecord
          ? 'Revisé el registro interno indicado.'
          : 'Revisé presencialmente el documento. No se guarda el número de documento.'),
        controlAffinity: ListTileControlAffinity.leading,
      ),
      FilledButton.icon(
        onPressed: _busy || !_verifiedPatient ||
            (_useAdmissionRecord && (_evidence.text.trim().length < 6 || _evidence.text.trim().length > 150)) ||
            !_validAdmissionEmail(_invitedPatientEmail.text.trim())
            ? null : () => _execute(() => _invitePatient(), showNotice: false),
        icon: const Icon(Icons.mark_email_read_outlined),
        label: const Text('Registrar y enviar invitación'),
      ),
      const SizedBox(height: 12),
      if (_patientInviteStatus != null) ...[
        OperatorNextStep(
          icon: Icons.mark_email_read_outlined,
          title: 'Estado de la invitación',
          message: _patientInviteStatus!,
          accent: OperatorPalette.teal,
          background: ColoresVitalia.verdeSuave,
        ),
        const SizedBox(height: 12),
      ],
      OutlinedButton.icon(
        onPressed: _busy || !_validAdmissionEmail(_invitedPatientEmail.text.trim()) ? null : () => _execute(_checkPatientActivation, showNotice: false),
        icon: const Icon(Icons.person_search_outlined),
        label: const Text('Consultar estado de activación'),
      ),

    ],
  );

  Future<void> _openPreadmissions() async {
    final lab = _labId;
    if (lab == null || _busy || !_preadmissionEnabled) return;
    await _execute(() async {
      if (!mounted || _labId != lab) return;
      await showDialog<void>(
        context: context, barrierDismissible: false,
        builder: (_) => _PreadmissionDialog(api: widget.api, lab: lab, onExpired: widget.onExpired),
      );
      if (mounted && _labId == lab) await _loadPatients(offset: 0);
    }, showNotice: false);
  }

  Widget _newOrder() => _section(
    'Crear orden sin derivación PDF',
    'Usa esta opción solo cuando corresponda al procedimiento del laboratorio. Si recibiste una solicitud médica, comienza en «Recibir solicitud». Si el laboratorio aún no tiene sedes activas, la orden puede quedar sin sede.',
    Icons.note_add_outlined, [
      const OperatorNextStep(
        title: 'Antes de registrar la orden',
        message: 'Selecciona una cuenta activa del laboratorio y verifica las prestaciones solicitadas. Nunca necesitas copiar un identificador técnico.',
      ),
      const SizedBox(height: 13),
      OutlinedButton.icon(
        onPressed: _busy || _labId == null ? null : _chooseOrderPatient,
        icon: const Icon(Icons.person_search_outlined),
        label: Text(_manualPatient == null
            ? 'Buscar y seleccionar paciente'
            : 'Cambiar paciente'),
      ),
      const SizedBox(height: 11),
      if (_manualPatient == null)
        const Text(
          'Busca por nombre o correo entre todos los pacientes activos del '
          'laboratorio. La búsqueda muestra hasta 20 resultados por página.',
        )
      else
        Container(
          decoration: BoxDecoration(
            color: ColoresVitalia.fondoAzul,
            borderRadius: BorderRadius.circular(10),
          ),
          child: ListTile(
            leading: const Icon(Icons.check_circle_outline),
            title: Text(_patientName(_manualPatient!)),
            subtitle: _patientName(_manualPatient!) ==
                    (_manualPatient!['email'] as String?)
                ? null
                : Text(_manualPatient!['email'] as String? ?? ''),
            trailing: IconButton(
              tooltip: 'Quitar paciente seleccionado',
              onPressed: _busy ? null : () =>
                  setState(() => _manualPatient = null),
              icon: const Icon(Icons.close),
            ),
          ),
        ),
      const SizedBox(height: 14),
      const Text('Seleccionar exámenes',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 7),
      Wrap(spacing: 7, runSpacing: 4, children: [
        for (final (code, label) in _catalog)
          FilterChip(
            label: Text(label),
            selected: _codes.contains(code),
            onSelected: _busy ? null : (selected) => setState(() {
              if (selected) {
                _codes.add(code);
              } else {
                _codes.remove(code);
              }
            }),
          ),
      ]),
      const SizedBox(height: 14),
      FilledButton.icon(
        onPressed: _busy || _manualPatient == null || _codes.isEmpty
            ? null
            : () => _execute(_createOrder, showNotice: false),
        icon: const Icon(Icons.add_circle_outline),
        label: const Text('Registrar orden'),
      ),
    ],
  );

  Widget _requestExtractionSummary() {
    final preview = _requestPreview;
    final readable = preview?['state'] == 'text_ready';
    final fields = <(String, Object?)>[
      ('Nombre completo', _requestIdentitySuggestions['fullName']),
      ('RUT/RUN', _requestIdentitySuggestions['identifier']),
      ('Fecha de nacimiento', _requestIdentitySuggestions['birthDate']),
      ('Correo', _requestIdentitySuggestions['email']),
      ('Teléfono (opcional)', _requestIdentitySuggestions['phone']),
      ('Sexo (opcional)', _requestIdentitySuggestions['sex']),
      ('Profesional solicitante', preview?['suggestedPrescriberName']),
      ('Fecha de solicitud', preview?['suggestedRequestDate']),
    ];
    bool present(Object? value) => value is String && value.trim().isNotEmpty;
    final missing = fields.where((field) => !present(field.$2))
        .map((field) => field.$1).toList();
    final identityCount = fields.take(6).where((field) => present(field.$2)).length;
    final examCodes = (preview?['suggestedExams'] as List? ?? [])
        .whereType<Map>().map((entry) => entry['code'])
        .whereType<String>().toSet();
    final exams = _catalog.where((entry) => examCodes.contains(entry.$1))
        .map((entry) => entry.$2).toList();
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: readable ? ColoresVitalia.azulSuave : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(readable ? Icons.check_circle_outline : Icons.info_outline,
                color: readable ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(child: Text(
                readable ? 'Documento procesado' :
                  preview == null ? 'No se pudo leer el PDF' : 'Lectura sin texto utilizable',
                style: Theme.of(context).textTheme.titleMedium,
              )),
            ]),
            const SizedBox(height: 6),
            if (readable) ...[
              Text(exams.length == 1 ? '1 examen identificado.' :
                '${exams.length} exámenes identificados.'),
              if (exams.isNotEmpty) Text(exams.join(' · ')),
              const SizedBox(height: 6),
              Text(identityCount == 0
                ? 'No se encontraron datos identificatorios del paciente.'
                : '$identityCount de 6 datos identificatorios encontrados.'),
              if (missing.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('No detectados: ${missing.join(', ')}.'),
                if (!present(preview?['suggestedRequestDate']))
                  const Text('La fecha de hoy es una sugerencia, no un dato del PDF.'),
              ],
              if (exams.isEmpty)
                const Text('Selecciona las prestaciones manualmente.'),
              const SizedBox(height: 6),
              const Text('Continúa identificando al paciente y coteja los datos con el PDF antes de crear la orden.'),
            ] else
              Text(_requestPreviewNotice!),
          ],
        ),
      ),
    );
  }

  bool get _hasRequestDocument =>
      _medicalRequestFile != null || _pendingRequestId != null;

  bool get _hasRequestPatient => _attachToExistingOrder
      ? _requestOrderId != null
      : _requestPatient.text.isNotEmpty;

  Widget _requestGuide({required bool expanded}) {
    final documentReady = _hasRequestDocument;
    final patientReady = _hasRequestPatient;
    final reviewed =
        _requestIdentityChecked &&
        _requestHumanChecked &&
        (_attachToExistingOrder || _requestExams.isNotEmpty);
    final current = !documentReady
        ? 0
        : !patientReady
        ? 1
        : !reviewed
        ? 2
        : 3;
    const stages = [
      'Documento de origen',
      'Identificar paciente',
      'Revisar exámenes',
      'Crear orden',
    ];
    final guide = TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Guía postanalítica'),
              scrollable: true,
              content: SizedBox(
                width: 540,
                child: SilWorkspaceProcessPath(initialStep: switch (current) {
                  0 => 0,
                  1 || 2 => 1,
                  _ => 2,
                }),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cerrar'),
                ),
              ],
            ),
          ),
          child: const Text('Ver guía'),
        );

    if (!expanded) {
      return Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SilWorkspaceStatus(
            label: 'Paso ${current + 1} de ${stages.length}',
            positive: true,
          ),
          Semantics(liveRegion: true, child: Text(stages[current])),
          guide,
        ],
      );
    }
    return SilWorkspaceSurface(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              'Paso ${current + 1} de ${stages.length}',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(height: 14),
          for (final (index, stage) in stages.indexed)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              decoration: BoxDecoration(
                color: index == current
                    ? const Color(0xFFD8EDCA)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  if (index < current)
                    const Icon(Icons.check_circle_outline, size: 19)
                  else
                    SizedBox(
                      width: 19,
                      child: Text('${index + 1}', textAlign: TextAlign.center),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      stage,
                      style: TextStyle(
                        fontWeight: index == current ? FontWeight.w800 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          guide,
        ],
      ),
    );
  }

  Widget _requestIntake() => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 740;
      final progress = _requestGuide(expanded: wide);
      final form = _requestForm();
      if (wide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 240, child: progress),
            const SizedBox(width: 24),
            Expanded(child: form),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [progress, const SizedBox(height: 14), form],
      );
    },
  );

  Widget _requestForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _section(
        'Documento de origen',
        'Carga la solicitud médica o recupera una derivación pendiente para continuar.',
        Icons.description_outlined,
        [
          if (_medicalRequestFile != null)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: Text(_medicalRequestFile!.name),
              subtitle: const Text('PDF seleccionado'),
            ),
          if (!_hasRequestDocument)
            FilledButton.icon(
              onPressed: _busy ? null : _pickMedicalRequest,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('Seleccionar solicitud PDF'),
            )
          else
            TextButton.icon(
              onPressed: _busy ? null : _pickMedicalRequest,
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Cambiar PDF'),
            ),
          const SizedBox(height: 10),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Vincular a una orden existente'),
            value: _attachToExistingOrder,
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    _attachToExistingOrder = value;
                    _requestIdentityChecked = false;
                    _requestHumanChecked = false;
                    if (value) _pendingRequestId = null;
                  }),
          ),
          if (!_attachToExistingOrder)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ColoresVitalia.azulSuave,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text('Retomar una derivación',
                      style: Theme.of(context).textTheme.titleMedium),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_pendingRequests.isNotEmpty)
                        SilRecordPicker(
                          label: 'Buscar derivación pendiente',
                          searchLabel: 'Buscar por archivo o correo del paciente',
                          selectedId: _pendingRequestId,
                          options: [
                            for (final pending in _pendingRequests)
                              (
                                id: pending['id'] as String,
                                title: pending['fileName'] as String,
                                detail: pending['patientEmail'] as String? ??
                                    'Paciente por identificar',
                              ),
                          ],
                          onSelected: _busy ? null : _selectPendingRequest,
                        )
                      else
                        const Text('No hay derivaciones pendientes.'),
                      IconButton.outlined(
                        onPressed: _busy ? null
                            : () => _execute(_loadPendingRequests, showNotice: false),
                        icon: const Icon(Icons.refresh_outlined),
                        tooltip: 'Actualizar derivaciones pendientes',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_medicalRequestFile != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () =>
                            _execute(_previewMedicalRequest, showNotice: false),
                  icon: _readingRequestPdf
                      ? const SizedBox(width: 18, height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.document_scanner_outlined),
                  label: Text(_readingRequestPdf
                      ? 'Leyendo documento…'
                      : _requestPreviewNotice == null || _requestPreview == null
                          ? 'Extraer datos del PDF'
                          : 'Volver a extraer datos'),
                ),
                if (!_attachToExistingOrder && _pendingRequestId == null)
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _execute(_savePendingRequest, showNotice: false),
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Guardar derivación pendiente'),
                  ),
              ],
            ),
          ],
          if (!_attachToExistingOrder) ...[
            if (_pendingRequestId != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () =>
                          _execute(_downloadPendingRequest, showNotice: false),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Descargar derivación pendiente original'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _requestPendingClosure,
                icon: const Icon(Icons.block_outlined),
                label: const Text('Cerrar derivación pendiente'),
              ),
              const SizedBox(height: 6),
              const Text(
                'El archivo está guardado en Vitalia. '
                'Puede retomar su recepción aunque cierre la sesión.',
              ),
            ],
          ],
          const SizedBox(height: 12),
          if (_readingRequestPdf)
            Semantics(liveRegion: true, child: const Text(
              'Extrayendo texto y buscando datos del paciente y exámenes…',
            ))
          else if (_requestPreviewNotice != null)
            _requestExtractionSummary(),
          if (_requestIdentitySuggestions.values.any(
            (v) => v is String && v.isNotEmpty,
          ))
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Datos identificatorios sugeridos por el PDF'),
              subtitle: const Text(
                'Coteja estas sugerencias con el documento.',
              ),
              children: [
                for (final field in <(String, String)>[
                  ('fullName', 'Nombre completo'),
                  ('identifier', 'RUT/RUN'),
                  ('birthDate', 'Fecha de nacimiento'),
                  ('email', 'Correo'),
                  ('phone', 'Teléfono'),
                  ('sex', 'Sexo'),
                ])
                  if (_requestIdentitySuggestions[field.$1]
                      case final String value)
                    ListTile(
                      dense: true,
                      title: Text(field.$2),
                      subtitle: SelectableText(value),
                    ),
              ],
            ),
        ],
      ),
      if (_hasRequestDocument) ...[
        const SizedBox(height: 12),
        _section(
          '2. Identificar al paciente',
          'Comprueba a quién pertenece la solicitud.',
          Icons.badge_outlined,
          [
            if (_attachToExistingOrder)
              DropdownButtonFormField<String>(
                initialValue: _requestOrderId,
                isExpanded: true,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Orden del paciente',
                ),
                items: [
                  for (final order in _workflowOrders.where(
                    (v) => v['status'] == 'registered',
                  ))
                    DropdownMenuItem<String>(
                      value: order['id'] as String,
                      child: Text(
                        _orderLabel(order),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _requestOrderId = value;
                        _requestIdentityChecked = false;
                        _requestHumanChecked = false;
                      }),
              )
            else ...[
              _field(
                _requestInviteEmail,
                'Correo del paciente',
                onChanged: (_) => setState(() {
                  _requestPatient.clear();
                  _requestIdentityEvidence.clear();
                  _requestPatientVerified = false;
                  _requestPatientStatus = null;
                  _requestIdentityChecked = false;
                  _requestHumanChecked = false;
                }),
              ),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _execute(_findRequestPatient, showNotice: false),
                icon: const Icon(Icons.person_search_outlined),
                label: const Text('Buscar paciente activado'),
              ),
              if (!_hasRequestPatient)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Invitar a un paciente nuevo'),
                  leading: const Icon(Icons.person_add_alt_1_outlined),
                  children: [
                    _identityMethod(_useRequestAdmissionRecord, (value) => setState(() {
                      _useRequestAdmissionRecord = value;
                      _requestPatientVerified = false; _requestIdentityEvidence.clear();
                    })),
                    const SizedBox(height: 8),
                    if (_useRequestAdmissionRecord)
                      _field(_requestIdentityEvidence, 'Folio del registro interno',
                        onChanged: (_) => setState(() => _requestPatientVerified = false))
                    else
                      const Text('Vitalia genera el folio al confirmar la verificación presencial.'),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Verifiqué la identidad antes de invitar',
                      ),
                      subtitle: const Text(
                        'El correo por sí solo no demuestra identidad. '
                        'No ingreses datos sensibles como evidencia.',
                      ),
                      value: _requestPatientVerified,
                      onChanged: _busy
                          ? null
                          : (value) => setState(
                              () => _requestPatientVerified = value ?? false,
                            ),
                    ),
                    OutlinedButton.icon(
                      // La invitación debe estar disponible tanto para un PDF local
                      // como para una derivación pendiente recuperada de PostgreSQL.
                      onPressed:
                          _busy ||
                              (_medicalRequestFile == null &&
                                  _pendingRequestId == null) ||
                              !_requestPatientVerified ||
                              (_useRequestAdmissionRecord &&
                                (_requestIdentityEvidence.text.trim().length < 6 ||
                                 _requestIdentityEvidence.text.trim().length > 150)) ||
                              !_validAdmissionEmail(_requestInviteEmail.text.trim())
                          ? null
                          : () => _execute(
                              () => _invitePatient(fromRequest: true),
                              showNotice: false,
                            ),
                      icon: const Icon(Icons.mark_email_read_outlined),
                      label: const Text('Emitir invitación de paciente'),
                    ),
                  ],
                ),
              if (_hasRequestPatient)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _openAdmissionProfile(
                    {'id': _requestPatient.text},
                    referral: Map<String, dynamic>.from(_requestIdentitySuggestions),
                  ),
                  icon: const Icon(Icons.badge_outlined),
                  label: const Text('Completar ficha del paciente'),
                ),
              if (_requestPatientStatus != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    _requestPatientStatus!,
                    style: const TextStyle(color: ColoresVitalia.azul),
                  ),
                ),
            ],
          ],
        ),
      ],
      if (_hasRequestDocument && _hasRequestPatient) ...[
        const SizedBox(height: 12),
        SilWorkspaceColumns(
          primary: _section(
            '3. Revisar la solicitud y los exámenes',
            'Coteja y ajusta los datos y las prestaciones antes de registrar.',
            Icons.playlist_add_check_outlined,
            [
              if (!_attachToExistingOrder) ...[
                const Text('Prestaciones solicitadas'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (code, label) in _catalog)
                      FilterChip(
                        label: Text(label),
                        selected: _requestExams.contains(code),
                        onSelected: _busy
                            ? null
                            : (selected) => setState(() {
                                if (selected) {
                                  _requestExams.add(code);
                                } else {
                                  _requestExams.remove(code);
                                }
                              }),
                      ),
                  ],
                ),
              ],
              const Text(
                'Identificador administrativo: Vitalia lo asigna automáticamente al registrar la solicitud.',
              ),
              const SizedBox(height: 8),
              _field(_requestPrescriber, 'Profesional solicitante',
                hint: 'Nombre indicado en la derivación',
                onChanged: (_) => setState(() => _requestHumanChecked = false)),
              _field(_requestDate, 'Fecha de solicitud médica (AAAA-MM-DD)',
                onChanged: (_) => setState(() => _requestHumanChecked = false)),
              const Text(
                'Fecha sugerida desde el PDF o, si falta, la de hoy. Coteja siempre con la orden médica.',
                style: TextStyle(
                  fontSize: 12,
                  color: ColoresVitalia.textoSecundario,
                ),
              ),
            ],
          ),
          secondary: _section(
            '4. Confirmar y crear la orden',
            'Confirma el cotejo para guardar la solicitud en una orden.',
            Icons.fact_check_outlined,
            [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Identidad del paciente contrastada'),
                subtitle: const Text(
                  'Comprueba que la solicitud corresponde al paciente vinculado.',
                ),
                value: _requestIdentityChecked,
                onChanged: _busy
                    ? null
                    : (v) =>
                          setState(() => _requestIdentityChecked = v ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Revisé el contenido del PDF original'),
                value: _requestHumanChecked,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _requestHumanChecked = v ?? false),
              ),
              if (_requestMissingFields.isNotEmpty)
                _missingFields(_requestMissingFields),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy || _requestMissingFields.isNotEmpty
                    ? null
                    : () => _execute(
                        _pendingRequestId != null && !_attachToExistingOrder
                          ? _completePendingRequest : _attachMedicalRequest,
                        showNotice: false,
                      ),
                  icon: const Icon(Icons.post_add_outlined),
                  label: Text(_attachToExistingOrder
                    ? 'Registrar solicitud' : 'Crear orden con solicitud'),
                ),
              ),
            ],
          ),
        ),
      ],
    ],
  );

  Widget _reportUpload() => _section(
    'Cargar informe para revisión',
    'Solo se reciben PDF ya validados externamente. '
        'El informe queda pendiente de revisión antes de publicarlo.',
    Icons.upload_file_outlined,
    [
      _field(
        _uploadOrderSearch,
        'Buscar orden por folio, nombre o correo',
        identifier: 'sil-upload-order-search',
        onSearch: () => _execute(
          () => _searchUploadOrders(offset: 0, search: _uploadOrderSearch.text.trim()),
          showNotice: false,
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _execute(
              () => _searchUploadOrders(offset: 0, search: _uploadOrderSearch.text.trim()),
              showNotice: false,
            ),
            icon: const Icon(Icons.search),
            label: const Text('Buscar órdenes disponibles'),
          ),
          if (_operatorSites.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 230),
              child: _siteFilter(_uploadSite, (value) {
                setState(() {
                  _uploadSite = value;
                  _uploadOrderResults = [];
                  _uploadSearchLoaded = true;
                  _uploadOffset = 0;
                  _uploadHasMore = false;
                  _selectUploadOrder(null);
                });
                _execute(() => _searchUploadOrders(offset: 0,
                    search: _uploadOrderSearch.text.trim()), showNotice: false);
              }, label: 'Sede de la orden'),
            ),
          if (_uploadSearchLoaded)
            TextButton(
              onPressed: _busy ? null : () {
                _uploadOrderSearch.clear();
                _execute(() => _searchUploadOrders(search: '', offset: 0), showNotice: false);
              },
              child: const Text('Limpiar búsqueda'),
            ),
          if (_uploadSearchLoaded && (_uploadOffset > 0 || _uploadHasMore)) ...[
            OutlinedButton(
              onPressed: _busy || _uploadOffset == 0 ? null : () => _execute(
                () => _searchUploadOrders(offset: _uploadOffset - 30),
                showNotice: false,
              ),
              child: const Text('Anteriores'),
            ),
            OutlinedButton(
              onPressed: _busy || !_uploadHasMore ? null : () => _execute(
                () => _searchUploadOrders(offset: _uploadOffset + 30),
                showNotice: false,
              ),
              child: const Text('Siguientes'),
            ),
          ],
        ],
      ),
      const SizedBox(height: 10),
      Semantics(
        liveRegion: true,
        child: Text(_uploadSearchLoaded
            ? '${_uploadOrderResults.length} ${_uploadOrderResults.length == 1 ? 'orden disponible' : 'órdenes disponibles'} en esta página'
            : 'Mostrando órdenes recientes. Usa Buscar órdenes disponibles para consultar el historial completo.'),
      ),
      const SizedBox(height: 8),
      Semantics(
        identifier: 'sil-upload-order',
        child: DropdownButtonFormField<String>(
          key: ValueKey('upload-${_labId}-${_uploadSearchTerm}-${_uploadOffset}-${_uploadOrderId}'),
          initialValue: _uploadOrderId,
          isExpanded: true,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: 'Seleccionar orden registrada',
            helperText: 'El informe se vinculará a la orden seleccionada.',
          ),
          items: [
            for (final order in _uploadChoices)
              DropdownMenuItem<String>(
                value: order['id'] as String,
                child: Text(
                  [_orderLabel(order), order['patientName'], order['siteName']]
                      .whereType<String>().where((value) => value.isNotEmpty).join(' · '),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: _busy
              ? null
              : (v) => setState(() => _selectUploadOrder(v)),
        ),
      ),
      if (_uploadSearchLoaded && _uploadOrderResults.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('No se encontraron órdenes registradas. Revisa el folio o busca por nombre.'),
        ),
      if (_uploadOrderId != null) ...[
        const SizedBox(height: 10),
        for (final order in _uploadChoices.where((row) => row['id'] == _uploadOrderId))
          Card(
            child: ListTile(
              leading: const Icon(Icons.assignment_turned_in_outlined),
              title: Text('Orden seleccionada: ${_folio(order)}'),
              subtitle: Text([order['patientName'] ?? 'Paciente no informado',
                order['siteName']].whereType<String>().join(' · ')),
            ),
          ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickPdf,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: Text(_pdf?.name ?? 'Elegir archivo PDF (máx. 2 MiB)'),
        ),
      ],
      if (_uploadOrderId != null && _pdf != null) ...[
        const SizedBox(height: 8),
        _field(
          _reportProfessional,
          'Profesional que autorizó el PDF',
          hint: 'Nombre que consta en la autorización del informe',
          onChanged: (_) => setState(() => _externallyAuthorized = false),
          identifier: 'sil-report-professional',
        ),
        _field(
          _reportReference,
          'Referencia de autorización externa',
          hint: 'Folio o identificador del registro de autorización',
          onChanged: (_) => setState(() => _externallyAuthorized = false),
          identifier: 'sil-report-reference',
        ),
        _field(_reportDate, 'Fecha de autorización (AAAA-MM-DD)',
          onChanged: (_) => setState(() => _externallyAuthorized = false)),
        OutlinedButton.icon(
          onPressed: _busy ? null : _selectReportDate,
          icon: const Icon(Icons.calendar_today_outlined),
          label: const Text('Elegir fecha de autorización'),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('El informe ya fue autorizado fuera de Vitalia'),
          value: _externallyAuthorized,
          onChanged: _busy
              ? null
              : (v) => setState(() => _externallyAuthorized = v ?? false),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text(
            'Confirmé que el PDF corresponde al paciente de la orden',
          ),
          value: _confirmedMatch,
          onChanged: _busy
              ? null
              : (v) => setState(() => _confirmedMatch = v ?? false),
        ),
        if (_reportMissingFields.isNotEmpty)
          _missingFields(_reportMissingFields),
        FilledButton.icon(
          onPressed: _busy || _reportMissingFields.isNotEmpty
              ? null
              : () => _execute(_attachReport, showNotice: false),
          icon: const Icon(Icons.upload_file_outlined),
          label: const Text('Adjuntar para revisión'),
        ),
      ],
    ],
  );

  void _setReviewSelection(Map<String, dynamic>? order) {
    _reviewOrderId = order?['id'] as String?;
    _reviewSelectedOrder = order;
    _reviewPdfDownloaded = false;
    _reviewConfirmed = false;
  }

  void _continueReview(Map<String, dynamic> order) {
    setState(() {
      if (_reviewOrderId != order['id']) _setReviewSelection(order);
      _error = null;
      _notice = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final detail = _reviewDetailKey.currentContext;
      if (detail != null) {
        _reviewDownloadFocus.requestFocus();
        Scrollable.ensureVisible(detail, alignment: 0.1);
      }
    });
  }

  Widget _reviewPanel() {
    final selected = _reviewSelectedOrder;
    final queue = _section(
      'Informes pendientes',
      '',
      Icons.inbox_outlined,
      [
        _field(_reviewSearchInput, 'Folio, nombre o correo del paciente',
          onSearch: _searchReviewQueue),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _searchReviewQueue,
              icon: const Icon(Icons.search),
              label: const Text('Buscar informes'),
            ),
            if (_operatorSites.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 215),
                child: _siteFilter(_reviewSite, (value) {
                  setState(() => _reviewSite = value);
                  _searchReviewQueue();
                }),
              ),
            if (_reviewSearch.isNotEmpty || _reviewSite.isNotEmpty)
              TextButton(
                onPressed: _busy ? null : () {
                  _reviewSearchInput.clear();
                  setState(() => _reviewSite = '');
                  _searchReviewQueue();
                },
                child: const Text('Limpiar filtros'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (!_busy)
          Semantics(
            liveRegion: true,
            child: Text(_reviewOrders.isEmpty
                ? 'No hay informes para los filtros seleccionados.'
                : '${_reviewOrders.length} informes en esta página'),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_reviewOffset > 0)
              OutlinedButton(
                onPressed: _busy ? null : () => _execute(
                  () => _changeReviewPage(_reviewOffset - _reviewPageSize), showNotice: false),
                child: const Text('Revisiones anteriores'),
              ),
            if (_reviewOffset > 0 || _moreReviewOrders)
              Text('Página ${_reviewOffset ~/ _reviewPageSize + 1}'),
            if (_moreReviewOrders && _reviewOffset < 10000)
              OutlinedButton(
                onPressed: _busy ? null : () => _execute(
                  () => _changeReviewPage(_reviewOffset + _reviewPageSize), showNotice: false),
                child: const Text('Revisiones siguientes'),
              ),
            IconButton.outlined(
              onPressed: _busy ? null : () => _execute(
                () => _loadReviewPage(offset: _reviewOffset), showNotice: false),
              icon: const Icon(Icons.refresh_outlined),
              tooltip: 'Actualizar revisiones',
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (final order in _reviewOrders)
          SilWorkbenchRow(
            key: ValueKey('sil-review-order-${order['id']}'),
            icon: Icons.description_outlined,
            selected: _reviewOrderId == order['id'],
            primary: Text(_folio(order), style: const TextStyle(fontWeight: FontWeight.w800)),
            secondary: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (order['patientName'] case final String name) Text(name),
                if (order['siteName'] case final String site) Text(site),
              ],
            ),
            action: Semantics(
              identifier: 'sil-review-order-${order['id']}',
              selected: _reviewOrderId == order['id'],
              child: FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _continueReview(order),
                icon: Icon(_reviewOrderId == order['id'] ? Icons.check_circle_outline : Icons.open_in_new),
                label: Text(_reviewOrderId == order['id']
                    ? 'Revisión abierta' : 'Abrir revisión'),
              ),
            ),
          ),
      ],
    );
    final detail = _section(
      selected == null ? 'Revisión y publicación' : 'Revisando ${_folio(selected)}',
      selected == null
          ? 'Selecciona un informe de la bandeja para revisar el PDF y su autorización.'
          : [_folio(selected), selected['patientName'], selected['siteName']]
              .whereType<String>().join(' · '),
      Icons.fact_check_outlined,
      [
        if (_reviewOrderId != null) ...[
          DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Icon(Icons.fact_check_outlined,
                    color: Theme.of(context).colorScheme.onPrimaryContainer),
                const SizedBox(width: 10),
                Expanded(child: Text(
                  'Revisión abierta · ${selected == null ? 'Informe seleccionado' : _folio(selected)}',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                )),
              ]),
            ),
          ),
          const SizedBox(height: 10),
          if (_error case final String error)
            Semantics(liveRegion: true, child: Text(error,
              style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const Text('Descarga el PDF original, coteja la autorización externa y confirma antes de publicar.'),
          const SizedBox(height: 8),
          SilWorkspaceStatus(
            label: _reviewPdfDownloaded
                ? 'Paso 1 completado · PDF preparado'
                : 'Paso 1 pendiente · Descargar PDF',
            positive: _reviewPdfDownloaded),
          const SizedBox(height: 8),
          FilledButton.icon(
            focusNode: _reviewDownloadFocus,
            onPressed: _busy
                ? null
                : () => _execute(_downloadReportForReview, showNotice: false),
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: const Text('Descargar PDF para revisión'),
          ),
        ],
        if (_reviewOrderId != null && _reviewPdfDownloaded) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: SilWorkspaceStatus(
              label: _reviewConfirmed
                  ? 'Paso 2 completado · Autorización cotejada'
                  : 'Paso 2 pendiente · Cotejar autorización externa',
              positive: _reviewConfirmed),
          ),
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text(
              'Confirmo que revisé el PDF y su autorización externa',
            ),
            value: _reviewConfirmed,
            onChanged: _busy || !_reviewPdfDownloaded
                ? null
                : (v) => setState(() => _reviewConfirmed = v ?? false),
          ),
          FilledButton.icon(
            onPressed: _busy || !_reviewConfirmed
                ? null
                : () => _execute(() async { await _publishReport(); }, showNotice: false),
            icon: const Icon(Icons.verified_outlined),
            label: const Text('Publicar informe'),
          ),
        ],
      ],
    );
    return SilWorkspaceColumns(
      primaryFlex: 7,
      secondaryFlex: 5,
      primary: queue,
      secondary: KeyedSubtree(key: _reviewDetailKey, child: detail),
    );
  }

  void _searchReviewQueue() {
    _execute(() async {
      setState(() {
        _reviewSearch = _reviewSearchInput.text.trim();
        _setReviewSelection(null);
      });
      await _loadReviewPage(offset: 0);
    }, showNotice: false);
  }

  Future<void> _loadPatients({required int offset, String? search}) async {
    final lab = _labId;
    if (lab == null) return;
    final term = search ?? _activePatientSearch;
    final query = Uri(queryParameters: {
      'limit': '$_patientPageSize', 'offset': '$offset', if (term.isNotEmpty) 'search': term,
    }).query;
    final data = await widget.api.silMainRequest('/labs/$lab/patients?$query');
    if (!mounted || _labId != lab) return;
    setState(() {
      _patients = (data['patients'] as List? ?? [])
          .map((entry) => Map<String,dynamic>.from(entry as Map)).toList();
      _patientOffset = offset;
      _activePatientSearch = term;
      _morePatients = data['hasMore'] == true;
      _preadmissionEnabled = data['preadmissionEnabled'] == true;
    });
  }

  void _openSection(_StationSection section, {String? orderStatus}) {
    if (_busy || section == _activeSection) return;
    setState(() {
      _activeSection = section;
      if (orderStatus != null) {
        _orderSearch.clear();
        _activeOrderSearch = '';
        _orderSite = '';
        _ordersPatient = null;
        _orderPage = [];
      }
    });
    if (section == _StationSection.patients) {
      _execute(() => _loadPatients(offset: 0), showNotice: false);
    } else if (section == _StationSection.orders) {
      _execute(() async {
        await _loadOrderPage(
          offset: orderStatus == null ? _orderOffset : 0,
          status: orderStatus,
        );
      }, showNotice: false);
    } else if (section == _StationSection.review && _canReview) {
      _execute(() => _loadReviewPage(offset: 0), showNotice: false);
    }
  }

  String _patientName(Map<String,dynamic> patient) {
    final name = [patient['givenNames'], patient['familyNames']].whereType<String>().join(' ').trim();
    return name.isEmpty ? patient['email'] as String : name;
  }

  Future<void> _searchPatients() =>
      _loadPatients(offset: 0, search: _patientSearch.text.trim());

  Widget _patientDirectory() => _section(
    'Directorio de pacientes', '',
    Icons.badge_outlined, [
      _field(_patientSearch, 'Buscar por nombre, correo o RUT verificado',
        onSearch: () => _execute(_searchPatients, showNotice: false)),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _execute(_searchPatients, showNotice: false),
            icon: const Icon(Icons.search),
            label: const Text('Buscar pacientes'),
          ),
          if (_activePatientSearch.isNotEmpty)
            TextButton(
              onPressed: _busy ? null : () {
                _patientSearch.clear();
                _execute(_searchPatients, showNotice: false);
              },
              child: const Text('Limpiar búsqueda'),
            ),
        ],
      ),
      if (!_busy)
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('Página ${_patientOffset ~/ _patientPageSize + 1} · ${_patients.length} pacientes en esta página'),
          ),
        ),
      if (_patientOffset > 0 || _morePatients)
        Wrap(spacing: 8, children: [
          OutlinedButton(
            onPressed: _busy || _patientOffset == 0 ? null :
              () => _execute(() => _loadPatients(offset: _patientOffset - _patientPageSize), showNotice: false),
            child: const Text('Anterior'),
          ),
          OutlinedButton(
            onPressed: _busy || !_morePatients || _patientOffset >= 10000 ? null :
              () => _execute(() => _loadPatients(offset: _patientOffset + _patientPageSize), showNotice: false),
            child: const Text('Siguiente'),
          ),
        ]),
      if (_patients.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: OperatorNextStep(
            icon: Icons.person_search_outlined,
            title: 'Sin pacientes en esta búsqueda',
            message: 'Prueba otro nombre, correo o RUT verificado. Si el paciente aún no tiene acceso, usa «Invitar paciente».',
          ),
        ),
      for (final patient in _patients)
        SilWorkbenchRow(
          icon: Icons.person_outline,
          primary: Text(_patientName(patient),
            style: const TextStyle(fontWeight: FontWeight.w700)),
          secondary: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_patientName(patient) != patient['email']) Text(patient['email'] as String),
              if (patient['identityStatus'] case final String status)
                Text(switch (status) {
                  'verified' => 'RUT verificado',
                  'declared' => 'Ficha declarada por la cuenta',
                  _ => 'Ficha de identidad sin completar',
                }),
            ],
          ),
          action: PopupMenuButton<String>(
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'profile', child: Text('Revisar ficha e identidad')),
              PopupMenuItem(value: 'patients', child: Text('Ver órdenes del paciente')),
              PopupMenuItem(value: 'requests', child: Text('Recibir solicitud')),
              PopupMenuItem(value: 'orders', child: Text('Crear orden manual')),
            ],
            child: const SizedBox(
              height: 48,
              child: Center(widthFactor: 1.3, child: Text('Acciones')),
            ),
            tooltip: 'Acciones del paciente: ${_patientName(patient)} (${patient['email']})',
            enabled: !_busy,
            onSelected: (action) {
              if (action == 'profile') {
                _openAdmissionProfile(patient);
                return;
              }
              final section = _StationSection.values.byName(action);
              if (section == _StationSection.patients) {
                _showPatientOrders(patient);
                return;
              }
              if (section == _StationSection.requests) {
                _requestPatient.text = patient['id'] as String;
                _requestInviteEmail.text = patient['email'] as String;
                _attachToExistingOrder = false;
                _requestIdentityChecked = false;
                _requestHumanChecked = false;
              } else {
                _manualPatient = patient;
              }
              _openSection(section);
            },
          ),
        ),
    ],
  );

  Future<void> _openAdmissionProfile(Map<String,dynamic> patient, {
    Map<String,dynamic>? referral,
  }) async {
    final lab = _labId;
    final id = patient['id'];
    if (lab == null || id is! String || _busy) return;
    final path = '/labs/$lab/patients/$id/profile';
    await _execute(() async {
      final data = await widget.api.silMainRequest(path);
      if (!mounted || _labId != lab) return;
      final saved = await showDialog<bool>(
        context: context, barrierDismissible: false,
        builder: (_) => _AdmissionProfileDialog(
          api: widget.api, path: path, initial: data,
          referral: referral,
          onExpired: widget.onExpired,
        ),
      );
      if (saved == true && mounted && _labId == lab) {
        await _loadPatients(offset: _patientOffset);
        if (mounted && _labId == lab) {
          setState(() => _notice = 'Ficha actualizada y cotejo registrado en auditoría.');
        }
      }
    }, showNotice: false);
  }

  List<SilWorkspaceTab> _operatorTabs() {
    final pending = _summaryCount(
      'inReview',_orders.where(_isReviewable).length);
    final destinations = [
      (_StationSection.dashboard, Icons.dashboard_outlined, 'Resumen'),
      (_StationSection.orders, Icons.assignment_outlined, 'Órdenes'),
      (_StationSection.requests, Icons.note_add_outlined, 'Recibir solicitud'),
      (_StationSection.patients, Icons.badge_outlined, 'Pacientes'),
      (_StationSection.clinical, Icons.science_outlined, 'Muestras y resultados'),
      if (_canReview)
        (_StationSection.review, Icons.fact_check_outlined, 'Revisión interna ($pending)'),
    ];
    return [
        for (final (section, icon, label) in destinations)
          SilWorkspaceTab(
            label: label, icon: icon,
            selected: _activeSection == section,
            onPressed: _busy ? null : () => _openSection(section),
          ),
    ];
  }

  List<SilWorkspaceTab> _adminTabs() => [
      SilWorkspaceTab(
        label: 'Laboratorios', icon: Icons.business_outlined,
        selected: _adminSection == _AdminSection.laboratories,
        onPressed: _busy ? null : () => setState(
          () => _adminSection = _AdminSection.laboratories),
      ),
      SilWorkspaceTab(
        label: 'Sedes', icon: Icons.location_on_outlined,
        selected: _adminSection == _AdminSection.sites,
        onPressed: _busy ? null : () => setState(() => _adminSection = _AdminSection.sites),
      ),
      SilWorkspaceTab(
        label: 'Operadores y permisos', icon: Icons.admin_panel_settings_outlined,
        selected: _adminSection == _AdminSection.operators,
        onPressed: _busy ? null : () => setState(
          () => _adminSection = _AdminSection.operators),
      ),
      SilWorkspaceTab(
        label: 'Actividad', icon: Icons.history_outlined,
        selected: _adminSection == _AdminSection.activity,
        onPressed: _busy ? null : () => setState(
          () => _adminSection = _AdminSection.activity),
      ),
  ];

  Widget _adminActivity() {
    final active = _labStaff.where((member) => member['active'] == true).length;
    final allowed = _labStaff.where((member) =>
        member['active'] == true && member['canReviewReports'] == true).length;
    final overview = SilWorkspaceSurface(
      padding: const EdgeInsets.all(20),
      child: SilAdministrationOverview(
        api: widget.api,
        onExpired: widget.onExpired,
      ),
    );
    final audit = SilWorkspaceSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: ColoresVitalia.azulSuave,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Icon(Icons.manage_history_outlined,
                    color: ColoresVitalia.azul, size: 24),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Auditoría administrativa',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(
            'Consulta los cambios de personal, invitaciones y sedes '
            'con el registro de quién realizó cada acción.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: ColoresVitalia.textoSecundario,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _showAdminHistory(invitations: false),
            icon: const Icon(Icons.history),
            label: const Text('Ver auditoría administrativa'),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          section: true,
          title: 'Estado administrativo',
          description: 'Resumen actualizado del personal y los permisos del laboratorio.',
          actions: [
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => _execute(_loadStaff, showNotice: false),
              icon: const Icon(Icons.refresh),
              label: const Text('Actualizar estado administrativo'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SilAdminMetrics(metrics: [
          SilAdminMetric(label: 'Operadores asociados',
            value: _staffLoaded ? _labStaff.length.toString() : '—',
            icon: Icons.people_outline, detail: 'Personal vinculado'),
          SilAdminMetric(label: 'Operadores activos',
            value: _staffLoaded ? active.toString() : '—',
            icon: Icons.check_circle_outline, detail: 'Con acceso habilitado'),
          SilAdminMetric(label: 'Permisos de revisión',
            value: _staffLoaded ? allowed.toString() : '—',
            icon: Icons.fact_check_outlined, detail: 'Operadores autorizados'),
        ]),
        const SizedBox(height: 18),
        LayoutBuilder(builder: (context, dimensions) {
          if (dimensions.maxWidth < 920) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                overview,
                const SizedBox(height: 14),
                audit,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 7, child: overview),
              const SizedBox(width: 18),
              Expanded(flex: 4, child: audit),
            ],
          );
        }),
      ],
    );
  }

  Widget _adminContent() => switch (_adminSection) {
    _AdminSection.laboratories => _laboratoryDirectory(),
    _AdminSection.sites => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(title: 'Sedes', actions: [_labSelector()]),
        if (_labId case final String labId) ...[
          const SizedBox(height: 16),
          SilAdminSites(
            key: ValueKey(labId),
            api: widget.api,
            labId: labId,
            labName: _labs.firstWhere((lab) => lab['id'] == labId)['displayName'] as String,
            onExpired: widget.onExpired,
          ),
        ],
      ],
    ),
    _AdminSection.operators =>
      _labId == null
          ? const SilWorkspaceHeading(
              section: true,
              title: 'Selecciona un laboratorio',
              description:
                  'Registra un laboratorio para gestionar su personal.',
            )
          : _staffDirectory(),
    _AdminSection.activity =>
      _labId == null
          ? const SilWorkspaceHeading(
              section: true,
              title: 'Selecciona un laboratorio',
              description: 'El estado administrativo corresponde al laboratorio seleccionado.',
            )
          : _adminActivity(),
  };

  Widget _dashboard() {
    final isTotal = _operatorSummary != null;
    final tasks = [
      (
        Icons.note_add_outlined,
        'Derivaciones pendientes',
        _summaryCount('pendingRequests', _pendingRequests.length),
        _StationSection.requests,
      ),
      (
        Icons.inventory_2_outlined,
        'Órdenes registradas',
        _summaryCount(
          'registered',
          _orders.where((o) => o['status'] == 'registered').length,
        ),
        _StationSection.orders,
      ),
      if (_canReview)
        (
          Icons.fact_check_outlined,
          'Informes por revisar',
          _summaryCount('inReview', _orders.where(_isReviewable).length),
          _StationSection.review,
        ),
    ];
    final totals = [
      ('Total de órdenes', _summaryCount('ordersTotal', _orders.length)),
      (
        'Informes publicados',
        _summaryCount(
          'published',
          _orders.where((o) => o['status'] == 'report_published').length,
        ),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _labSelector(),
              IconButton.outlined(
                onPressed: _busy
                    ? null
                    : () => _execute(_loadLabs, showNotice: false),
                tooltip: 'Actualizar estación',
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        SilOperatorDeskBanner(
          action: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD8EDCA),
              foregroundColor: const Color(0xFF18382C),
            ),
            onPressed: _busy ? null : () => _openSection(_StationSection.requests),
            icon: const Icon(Icons.note_add_outlined),
            label: const Text('Recibir solicitud de exámenes'),
          ),
        ),
        const SizedBox(height: 28),
        SilWorkspaceHeading(
          section: true,
          key: ValueKey(isTotal ? 'sil-summary-full' : 'sil-summary-recent'),
          title: 'Tareas del laboratorio',
          description: isTotal
              ? 'Tareas y órdenes visibles según tus permisos de sede.'
              : 'Cifras parciales de los registros recientes cargados.',
        ),
        const SizedBox(height: 14),
        LayoutBuilder(builder: (context, constraints) {
          const gap = 16.0;
          final columns = constraints.maxWidth >= tasks.length * 218
              ? tasks.length
              : constraints.maxWidth >= 500 ? 2 : 1;
          final tileWidth = (constraints.maxWidth - gap * (columns - 1)) / columns;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final (icon, title, count, section) in tasks)
                SizedBox(
                  width: tileWidth,
                  child: SilWorkspaceSurface(
                    child: InkWell(
                      onTap: _busy
                          ? null
                          : () => _openSection(
                              section,
                              orderStatus: section == _StationSection.orders
                                  ? 'registered' : null,
                            ),
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Icon(
                                  icon,
                                  color: section == _StationSection.review && count > 0
                                      ? const Color(0xFF824C00)
                                      : ColoresVitalia.azul,
                                ),
                                const Icon(Icons.arrow_forward, size: 18),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '$count',
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                            Text(
                              title,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        }),
        const SizedBox(height: 24),
        SilWorkspaceColumns(
          primaryFlex: 7,
          secondaryFlex: 4,
          primary: _ordersPanel(recent: true),
          secondary: _section(
            'Acciones del laboratorio',
            '',
            Icons.bolt_outlined,
            [
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openSection(_StationSection.orders),
                icon: const Icon(Icons.assignment_outlined),
                label: const Text('Consultar todas las órdenes'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openSection(_StationSection.patients),
                icon: const Icon(Icons.badge_outlined),
                label: const Text('Buscar un paciente'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 24,
          runSpacing: 10,
          children: [
            for (final (title, count) in totals)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: Text(title)),
                  const SizedBox(width: 8),
                  Text('$count'),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _operatorSubpage({
    required String title,
    String? description,
    required Widget child,
    Widget? support,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DecoratedBox(
        decoration: const BoxDecoration(
          color: ColoresVitalia.blanco,
          borderRadius: BorderRadius.all(Radius.circular(18)),
          border: Border.fromBorderSide(BorderSide(color: ColoresVitalia.borde)),
          boxShadow: [BoxShadow(color: Color(0x15102C28), blurRadius: 16, offset: Offset(0, 5))],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: SilWorkspaceHeading(
            title: title,
            description: description,
            actions: [_labSelector()],
          ),
        ),
      ),
      const SizedBox(height: 18),
      if (support != null) ...[
        support,
        const SizedBox(height: 14),
      ],
      child,
    ],
  );

  Widget _station() {
    if (_labId == null) return const SizedBox.shrink();
    return switch (_activeSection) {
      _StationSection.dashboard => _dashboard(),
      _StationSection.orders => _operatorSubpage(
        title: 'Órdenes',
        support: SilWorkspaceColumns(
          primary: SilWorkspaceDisclosure(
            title: 'Cargar informe para revisión',
            icon: Icons.upload_file_outlined,
            child: _reportUpload(),
          ),
          secondary: SilWorkspaceDisclosure(
            title: 'Crear orden sin derivación PDF',
            icon: Icons.post_add_outlined,
            child: _newOrder(),
          ),
        ),
        child: _ordersPanel(),
      ),
      _StationSection.requests => _operatorSubpage(
        title: 'Recibir solicitud',
        child: _requestIntake(),
      ),
      _StationSection.patients => _operatorSubpage(
        title: 'Pacientes',
        support: SilWorkspaceColumns(
          primary: SilWorkspaceDisclosure(
            title: 'Registrar acceso sin orden médica',
            icon: Icons.person_add_alt_1_outlined,
            child: _patientLink(),
          ),
          secondary: OutlinedButton.icon(
            onPressed: _busy ? null : _redeemPatientLink,
            icon: const Icon(Icons.link),
            label: const Text('Vincular cuenta existente'),
          ),
        ),
        child: _patientDirectory(),
      ),
      _StationSection.clinical => _operatorSubpage(
        title: 'Control de muestras y resultados',
        description: 'Selecciona una orden registrada para continuar con muestras y resultados.',
        support: _workflowOrders.isEmpty
            ? OperatorNextStep(
                icon: Icons.science_outlined,
                title: 'No hay órdenes disponibles',
                message: 'Primero recibe una solicitud médica y registra su orden. Después aparecerá aquí para continuar con el trabajo del laboratorio.',
                action: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _openSection(_StationSection.requests),
                  icon: const Icon(Icons.upload_file_outlined),
                  label: const Text('Recibir solicitud médica'),
                ),
              )
            : null,
        child: _section(
          'Muestras y resultados',
          'Abre una orden de la estación o busca en el directorio completo por sede y folio.',
          Icons.science_outlined, [
            TextButton.icon(
              onPressed: _busy ? null : () => _openSection(_StationSection.orders),
              icon: const Icon(Icons.manage_search_outlined),
              label: const Text('Buscar en todas las órdenes'),
            ),
            const SizedBox(height: 8),
            SilMainClinicalPanel(
              key: ValueKey(_labId),
              api: widget.api,
              labId: _labId!,
              orders: _workflowOrders.toList(),
              initialOrderId: _clinicalOrder?['id'] as String?,
              onOrderChanged: (id) => _clinicalOrder =
                _workflowOrders.firstWhere((order) => order['id'] == id),
              canReview: _canReview,
              onReportGenerated: (id) {
                final order = _workflowOrders.firstWhere((row) => row['id'] == id);
                _openReportReview(_folio(order));
              },
              onExpired: widget.onExpired,
            ),
          ],
        ),
      ),
      _StationSection.review => _canReview
          ? _operatorSubpage(
              title: 'Bandeja de revisión',
              child: _reviewPanel(),
            )
          : _dashboard(),
    };
  }

  Widget _labSelector() {
    if (_labs.isEmpty) {
      if (_busy) return const SizedBox.shrink();
      return Text(_admin
          ? 'Registra un laboratorio para comenzar.'
          : 'No tienes laboratorios asociados. Solicita acceso a administración.');
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: DropdownButtonFormField<String>(
        initialValue: _labId,
        isExpanded: true,
        decoration: const InputDecoration(
          border: OutlineInputBorder(), labelText: 'Laboratorio', isDense: true,
        ),
        items: [
          for (final lab in _labs)
            DropdownMenuItem<String>(
              value: lab['id'] as String,
              child: Text(lab['displayName'] as String, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _busy ? null : _selectLab,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) {
      final showProfileLabel = viewport.maxWidth >= 760;
      return Scaffold(
      backgroundColor: ColoresVitalia.fondoAzul,
      appBar: AppBar(
        backgroundColor: ColoresVitalia.superficie,
        surfaceTintColor: Colors.transparent,
        title: const SilWorkspaceBrand(),
        actions: [
          if (_operator)
            showProfileLabel
                ? TextButton.icon(
                    onPressed: _busy ? null : _openOperatorProfile,
                    icon: const Icon(Icons.account_circle_outlined),
                    label: const Text('Mi perfil y permisos'),
                  )
                : IconButton(
                    onPressed: _busy ? null : _openOperatorProfile,
                    tooltip: 'Mi perfil y permisos',
                    icon: const Icon(Icons.account_circle_outlined),
                  ),
          if (_admin && MediaQuery.sizeOf(context).width >= 700)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(child: SilWorkspaceRoleLabel(
                label: _admin ? 'Administrador' : 'Operador',
                icon: _admin ? Icons.admin_panel_settings_outlined :
                  Icons.medical_services_outlined,
              )),
            ),
          IconButton(
            onPressed: widget.onLogout,
            tooltip: 'Cerrar sesión',
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, _) {
          final tabs = _admin ? _adminTabs() : _operatorTabs();
          final label = _admin
              ? 'Navegación de administración'
              : 'Navegación del operador';
          final content = LayoutBuilder(builder: (context, constraints) {
                return SingleChildScrollView(
                  key: ValueKey((_activeSection, _adminSection)),
                  padding: EdgeInsets.symmetric(
                    horizontal: constraints.maxWidth < 600 ? 16 : 28,
                    vertical: constraints.maxWidth < 600 ? 20 : 26,
                  ),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1480),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_admin && _adminSection == _AdminSection.activity) ...[
                            SilWorkspaceHeading(
                              title: 'Actividad del laboratorio',
                              description: 'Supervisa sedes, personal y operaciones administrativas.',
                              actions: [_labSelector()],
                            ),
                            const SizedBox(height: 18),
                          ],
                          if (_busy)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 18),
                              child: Semantics(
                                liveRegion: true,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    LinearProgressIndicator(
                                      semanticsLabel: 'Procesando operación en Vitalia'),
                                    SizedBox(height: 8),
                                    Text('Procesando tu acción. Los botones se habilitarán al terminar.',
                                      style: TextStyle(
                                        color: ColoresVitalia.textoSecundario,
                                        fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                            ),
                          if (_error != null || _notice != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 20),
                              child: Semantics(
                                liveRegion: true,
                                child: OperatorNextStep(
                                  icon: _error != null
                                      ? Icons.error_outline : Icons.check_circle_outline,
                                  title: _error != null ? 'Revisa la operación' : 'Operación completada',
                                  message: _error ?? _notice!,
                                  accent: _error != null
                                      ? ColoresVitalia.error : ColoresVitalia.verde,
                                  background: _error != null
                                      ? ColoresVitalia.errorSuave : ColoresVitalia.verdeSuave,
                                  action: _error == null && _noticeAction != null
                                      ? FilledButton.icon(
                                          onPressed: _busy ? null : _noticeAction!.run,
                                          icon: const Icon(Icons.arrow_forward),
                                          label: Text(_noticeAction!.label),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                          if (_operator)
                            _labId == null ? _labSelector() : _station(),
                          if (_admin) _adminContent(),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),
                );
          });
          return Column(
            children: [
              SilWorkspaceTopNavigation(label: label, tabs: tabs),
              Expanded(child: content),
            ],
          );
        }),
      ),
    );
    },
  );
}


/// Edición supervisada de una ficha vinculada; no crea cuentas ni cambia correos.
class _AdmissionProfileDialog extends StatefulWidget {
  const _AdmissionProfileDialog({required this.api, required this.path,
    required this.initial, required this.onExpired, this.referral});
  final AuthApi api;
  final String path;
  final Map<String,dynamic> initial;
  final Map<String,dynamic>? referral;
  final VoidCallback onExpired;
  @override
  State<_AdmissionProfileDialog> createState() => _AdmissionProfileDialogState();
}
class _AdmissionProfileDialogState extends State<_AdmissionProfileDialog> {
  final _form = GlobalKey<FormState>();
  late final Map<String,TextEditingController> _fields;
  late final Map? _profile;
  late final bool _referralMismatch;
  late String _reason;
  bool _confirmed = false, _saving = false;
  String? _error;
  static const _labels = {
    'firstName':'Primer nombre','additionalNames':'Otros nombres',
    'firstSurname':'Primer apellido','secondSurname':'Segundo apellido',
    'birthDate':'Fecha de nacimiento (AAAA-MM-DD)','rut':'RUT (si corresponde)',
    'phone':'Teléfono (opcional)',
  };
  @override
  void initState() {
    super.initState();
    _profile = widget.initial['profile'] as Map?;
    _reason = _profile == null ? 'initial_admission' : 'document_review';
    _fields = {for (final key in _labels.keys)
      key: TextEditingController(text: _profile?[key] as String? ?? '')};
    final referral = widget.referral;
    final suggestedEmail = (referral?['email'] as String?)?.trim().toLowerCase();
    final accountEmail = (widget.initial['email'] as String?)?.trim().toLowerCase();
    _referralMismatch = suggestedEmail != null && suggestedEmail.isNotEmpty &&
        suggestedEmail != accountEmail;
    // Sugerencias solo para una ficha nueva. Nunca sobrescribir una existente.
    // El operador debe cotejar el documento y confirmar antes de guardar.
    if (referral != null && _profile == null && !_referralMismatch) {
      for (final (key, source) in [
        ('birthDate', 'birthDate'), ('rut', 'identifier'), ('phone', 'phone'),
      ]) {
        final value = referral[source];
        if (value is String) _fields[key]!.text = value;
      }
      final fullName = (referral['fullName'] as String?)?.trim() ?? '';
      final parts = fullName.split(RegExp(r'\s+'));
      // No adivinar la separación de nombres compuestos o apellidos.
      if (parts.length == 2) {
        _fields['firstName']!.text = parts.first;
        _fields['firstSurname']!.text = parts.last;
      }
    }
  }
  @override
  void dispose() {
    for (final controller in _fields.values) { controller.dispose(); }
    super.dispose();
  }
  bool get _identityChanged => _labels.keys.where((key) => key != 'phone').any((key) =>
    (_profile?[key] as String? ?? '') != _fields[key]!.text.trim());
  Future<void> _save() async {
    if (_saving || _referralMismatch || !_confirmed || !_form.currentState!.validate()) return;
    if (_profile?['rutVerified'] == true && _identityChanged && _reason != 'identity_rectification') {
      setState(() => _error = 'Selecciona Rectificación de identidad si modificas datos verificados.');
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      await widget.api.silMainRequest(widget.path, body: {
        'profile': {
          'revision': _profile?['revision'],
          for (final entry in _fields.entries)
            entry.key: entry.value.text.trim().isEmpty ? null : entry.value.text.trim(),
        },
        'identityConfirmed': true, 'reason': _reason,
      });
      if (mounted) Navigator.pop(context, true);
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) { Navigator.pop(context); widget.onExpired(); return; }
      setState(() => _error = error.status == 409
        ? 'No se guardó: la ficha cambió, el RUT ya está asociado o la rectificación no es válida. Revisa los datos o vuelve a abrir la ficha.'
        : error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    final history = (widget.initial['history'] as List? ?? []).whereType<Map>();
    return PopScope(canPop: !_saving, child: AlertDialog(
      scrollable: true, title: const Text('Ficha e identidad'),
      content: SizedBox(width: 540, child: Form(key: _form, child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.initial['email'] as String? ?? '', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Text(_profile?['rutVerified'] == true ? 'RUT verificado' :
            'Identidad pendiente de cotejo', style: Theme.of(context).textTheme.labelLarge),
          const Text('Coteja el documento original en presencia del paciente. No cambies la ficha para asignarla a otra persona.'),
          if (_referralMismatch)
            const Text('El correo de la derivación no coincide con la cuenta. No se copiaron sugerencias; comprueba la identidad antes de continuar.')
          else if (widget.referral?.values.any((value) => value is String && value.isNotEmpty) == true) ...[
            const SizedBox(height: 8),
            const Text('Datos sugeridos por la derivación. Confirma cada campo antes de guardar. La ficha existente no se sobrescribe.'),
            if (widget.referral?['fullName'] case final String fullName)
              SelectableText('Nombre en el PDF: $fullName'),
          ],
          const SizedBox(height: 12),
          for (final entry in _labels.entries)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: TextFormField(
              controller: _fields[entry.key], enabled: !_saving,
              maxLength: entry.key == 'rut' ? 20 : entry.key == 'birthDate' ? 10 : entry.key == 'phone' ? 40 : 150,
              decoration: InputDecoration(labelText: entry.value, counterText: ''),
              onChanged: (_) => setState(() { _confirmed = false; _error = null; }),
              validator: (value) {
                final text = value?.trim() ?? '';
                if (const {'firstName','firstSurname','birthDate'}.contains(entry.key) && text.isEmpty) return 'Completa este dato.';
                if (entry.key == 'birthDate' && !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return 'Usa AAAA-MM-DD.';
                if (entry.key == 'rut' && _profile?['rut'] != null && text.isEmpty) return 'No elimines el identificador existente.';
                return null;
              },
            )),
          DropdownButtonFormField<String>(
            initialValue: _reason, isExpanded: true, decoration: const InputDecoration(labelText: 'Motivo'),
            items: [
              if (_profile == null) const DropdownMenuItem(value: 'initial_admission', child: Text('Admisión inicial')),
              if (_profile != null) ...const [
                DropdownMenuItem(value: 'document_review', child: Text('Cotejo documental')),
                DropdownMenuItem(value: 'identity_rectification', child: Text('Rectificación de identidad')),
              ],
            ],
            onChanged: _saving ? null : (value) => setState(() { _reason = value!; _confirmed = false; }),
          ),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _confirmed,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Confirmo el cotejo presencial del documento y los datos de esta persona.'),
            subtitle: const Text('Se registrarán los campos modificados, no sus valores, y el responsable.'),
            onChanged: _saving ? null : (value) => setState(() => _confirmed = value == true)),
          if (_error != null) Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          if (history.isNotEmpty) ...[
            const Divider(), Text('Últimos cotejos en este laboratorio', style: Theme.of(context).textTheme.titleSmall),
            for (final row in history) ListTile(dense: true, contentPadding: EdgeInsets.zero,
              title: Text(switch (row['reason']) {
                'initial_admission' => 'Admisión inicial',
                'identity_rectification' => 'Rectificación de identidad',
                _ => 'Cotejo documental',
              }),
              subtitle: Text('${row['actorEmail'] ?? ''} · ${row['createdAt'] ?? ''}\nCampos: ${(row['changedFields'] as List? ?? []).map((key) => _labels[key] ?? (key == 'rutVerification' ? 'Verificación del RUT' : key)).join(', ')}'),
            ),
          ],
        ],
      ))),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving || _referralMismatch || !_confirmed ? null : _save,
          child: Text(_saving ? 'Guardando…' : 'Guardar y verificar')),
      ],
    ));
  }
}


class _PreadmissionDialog extends StatefulWidget {
  const _PreadmissionDialog({required this.api,required this.lab,required this.onExpired});
  final AuthApi api;
  final String lab;
  final VoidCallback onExpired;
  @override
  State<_PreadmissionDialog> createState() => _PreadmissionDialogState();
}

class _PreadmissionDialogState extends State<_PreadmissionDialog> {
  final _form = GlobalKey<FormState>();
  static const _labels = {
    'email':'Correo electrónico','firstName':'Primer nombre','additionalNames':'Otros nombres',
    'firstSurname':'Primer apellido','secondSurname':'Segundo apellido',
    'birthDate':'Fecha de nacimiento (AAAA-MM-DD)','rut':'RUT (si corresponde)','phone':'Teléfono',
  };
  final _fields = {for (final key in _labels.keys) key: TextEditingController()};
  bool _busy = true, _confirmed = false;
  String? _message, _editingId, _editingRevision;
  List<Map> _pending = [];
  String get _path => '/labs/${widget.lab}/preadmissions';
  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() {
    for (final controller in _fields.values) { controller.dispose(); }
    super.dispose();
  }
  Future<void> _refresh() async {
    final result = await widget.api.silMainRequest(_path);
    if (mounted) setState(() => _pending = (result['admissions'] as List).whereType<Map>().toList());
  }
  Future<void> _load() async {
    try { await _refresh(); }
    on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  void _handle(AuthFailure error) {
    if (!mounted) return;
    if (error.status == 401) { Navigator.pop(context); widget.onExpired(); return; }
    setState(() => _message = error.status == 409
      ? 'Existe una ficha, cuenta o RUT asociado, o cambió el estado. Revisa las admisiones pendientes.'
      : error.message);
  }
  Future<void> _save() async {
    if (_busy || !_confirmed || !_form.currentState!.validate()) return;
    setState(() { _busy = true; _message = null; });
    try {
      final editing = _editingId != null;
      final result = await widget.api.silMainRequest(editing ? '$_path/$_editingId' : _path, body: {
        if (!editing) 'email':_fields['email']!.text.trim().toLowerCase(),
        if (editing) 'revision':_editingRevision,
        'identityConfirmed':true,
        'profile': {for (final entry in _fields.entries.where((e) => e.key != 'email'))
          entry.key:entry.value.text.trim().isEmpty ? null : entry.value.text.trim()},
      });
      if (!mounted) return;
      for (final controller in _fields.values) { controller.clear(); }
      setState(() {
        _confirmed = false;
        _editingId = null;
        _editingRevision = null;
        _message = editing ? 'Ficha pendiente rectificada y cotejo registrado.' : result['delivery'] == 'accepted'
          ? 'Ficha registrada. Gmail aceptó la invitación; el código se envió únicamente al paciente.'
          : 'Ficha pendiente, pero no se confirmó el envío. Cancela la admisión y vuelve a registrarla cuando el correo esté disponible.';
      });
      await _refresh();
    } on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  Future<void> _edit(Map row) async {
    if (_busy) return;
    setState(() { _busy = true; _message = null; });
    try {
      final result = await widget.api.silMainRequest('$_path/${row['id']}');
      if (!mounted) return;
      final data = result['admission'] as Map;
      for (final entry in _fields.entries) {
        entry.value.text = data[entry.key] as String? ?? '';
      }
      setState(() {
        _editingId = data['id'] as String;
        _editingRevision = data['revision'] as String;
        _confirmed = false;
        _message = 'Editando ficha pendiente. El correo de la invitación no puede modificarse.';
      });
    } on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  void _clearEdit() {
    for (final controller in _fields.values) { controller.clear(); }
    setState(() {
      _editingId = null; _editingRevision = null; _confirmed = false; _message = null;
    });
  }
  Future<void> _cancel(Map row) async {
    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Cancelar admisión'),
      content: const Text('Se invalidará la invitación y se retirarán los datos personales pendientes.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('Volver')),
        FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('Cancelar admisión')),
      ],
    ));
    if (!mounted || confirm != true || _busy) return;
    setState(() { _busy = true; _message = null; });
    try {
      await widget.api.silMainRequest('$_path/${row['id']}/cancel',body:{});
      await _refresh();
      if (mounted) {
        if (_editingId == row['id']) _clearEdit();
        setState(() => _message = 'Admisión cancelada e invitación invalidada.');
      }
    } on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  @override
  Widget build(BuildContext context) => PopScope(canPop: !_busy, child: AlertDialog(
    scrollable: true, title: const Text('Admisión previa a la activación'),
    content: SizedBox(width: 580,child: Form(key:_form,child:Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min,
      children:[
        const Text('Registra la ficha después de cotejar el documento original. El paciente recibirá el código exclusivamente por correo. No se necesita una orden médica.'),
        const SizedBox(height:12),
        for (final entry in _labels.entries) Padding(padding:const EdgeInsets.only(bottom:8),child:TextFormField(
          controller:_fields[entry.key],enabled:!_busy && !(_editingId != null && entry.key == 'email'),
          maxLength:entry.key=='email'?254:entry.key=='rut'?20:entry.key=='birthDate'?10:entry.key=='phone'?40:150,
          keyboardType:entry.key=='email'?TextInputType.emailAddress:null,
          decoration:InputDecoration(labelText:entry.value,counterText:''),
          onChanged:(_) => setState(() { _confirmed=false; }),
          validator:(value){
            final text=value?.trim()??'';
            if(const {'email','firstName','firstSurname','birthDate'}.contains(entry.key)&&text.isEmpty)return 'Completa este dato.';
            if(entry.key=='email'&&(!text.contains('@')||text.contains(' ')))return 'Revisa el correo.';
            if(entry.key=='birthDate'&&!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text))return 'Usa AAAA-MM-DD.';
            return null;
          },
        )),
        CheckboxListTile(value:_confirmed,contentPadding:EdgeInsets.zero,
          title:const Text('Confirmo el cotejo presencial de identidad y el correo indicado por el paciente.'),
          onChanged:_busy?null:(value)=>setState(()=>_confirmed=value==true)),
        FilledButton(onPressed:_busy||!_confirmed?null:_save,
          child:Text(_editingId == null ? 'Registrar ficha y enviar invitación' : 'Guardar rectificación')),
        if (_editingId != null)
          TextButton(onPressed:_busy?null:_clearEdit,child:const Text('Salir de la edición')),
        if(_busy)const LinearProgressIndicator(),
        if(_message!=null)Semantics(liveRegion:true,child:Text(_message!)),
        const Divider(height:28),
        Text('Admisiones pendientes',style:Theme.of(context).textTheme.titleMedium),
        if(_pending.isEmpty)const Text('No hay admisiones pendientes.'),
        for(final row in _pending) ListTile(contentPadding:EdgeInsets.zero,
          title:Text('${row['name']??''}'),
          subtitle:Text('${row['email']??''}\nVence: ${row['expiresAt']??''}'),
          trailing:Wrap(spacing:4,children:[
            IconButton(tooltip:'Editar ficha pendiente',onPressed:_busy?null:()=>_edit(row),icon:const Icon(Icons.edit_outlined)),
            TextButton(onPressed:_busy?null:()=>_cancel(row),child:const Text('Cancelar')),
          ])),
      ],
    ))),
    actions:[TextButton(onPressed:_busy?null:()=>Navigator.pop(context),child:const Text('Cerrar'))],
  ));
}
).hasMatch(value) &&
        date.toIso8601String().substring(0, 10) == value &&
        !date.isAfter(DateTime.now());
  }

  List<String> get _requestMissingFields => [
    if (!_hasRequestDocument) 'Selecciona la derivación PDF.',
    if (!_hasRequestPatient) 'Selecciona al paciente o la orden correspondiente.',
    if (!_attachToExistingOrder && _requestExams.isEmpty) 'Selecciona al menos un examen.',
    if (_requestPrescriber.text.trim().length < 3 ||
        _requestPrescriber.text.trim().length > 150) 'Indica el nombre del profesional solicitante (3 a 150 caracteres).',
    if (!_validPastDate(_requestDate.text)) 'Indica una fecha real de solicitud, no futura (AAAA-MM-DD).',
    if (!_requestIdentityChecked) 'Confirma la identidad del paciente.',
    if (!_requestHumanChecked) 'Confirma el cotejo del PDF original.',
  ];

  List<String> get _reportMissingFields => [
    if (_reportProfessional.text.trim().length < 3 ||
        _reportProfessional.text.trim().length > 150) 'Indica el profesional que autorizó el informe.',
    if (_reportReference.text.trim().length < 6 ||
        _reportReference.text.trim().length > 150) 'Indica el folio de autorización (6 a 150 caracteres).',
    if (!_validPastDate(_reportDate.text)) 'Indica una fecha de autorización válida y no futura.',
    if (!_externallyAuthorized) 'Confirma la autorización profesional.',
    if (!_confirmedMatch) 'Confirma que el PDF corresponde al paciente.',
  ];

  Widget _missingFields(List<String> fields) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(fields.join('\n'),
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
    ),
  );

  Future<void> _completePendingRequest() async {
    if (_requestMissingFields.isNotEmpty) {
      throw AuthFailure(_requestMissingFields.join(' '));
    }
    final lab=_labId,id=_pendingRequestId;
    final patientId=_requireUuid(_requestPatient.text);
    final email=_requestInviteEmail.text.trim().toLowerCase();
    if(lab==null||id==null||patientId==null||!email.contains('@')||
        _requestExams.isEmpty||!_requestIdentityChecked||!_requestHumanChecked){
      throw const AuthFailure('Selecciona una cuenta activada, las prestaciones '
        'y confirma que cotejaste la identidad y el PDF original.');
    }
    final pending = _pendingRequests.where((row) => row['id'] == id).firstOrNull;
    final site = await _chooseOrderSite(lab, preferredSite: pending?['siteId'] as String?);
    if (!site.proceed) return;
    final completion=await widget.api.silMainRequest(
      '/labs/$lab/medical-requests/pending/$id/complete',body:{
        'patientId':patientId,'patientEmail':email,
        'examCodes':_requestExams.toList(),
        if (site.siteId != null) 'siteId': site.siteId,
        'prescriberName':_requestPrescriber.text.trim(),
        'requestDate':_requestDate.text.trim(),
        'patientIdentityConfirmed':true,'humanReviewConfirmed':true,
      });
    if(!mounted)return;
    final reference=(completion['request'] as Map?)?['documentReference'] as String?;
    setState((){
      final order=completion['order'];
      _orderNextStep(order is Map ? Map<String,dynamic>.from(order) : null,
        reference==null ? 'Orden y solicitud registradas correctamente.'
          : 'Orden creada. Identificador de solicitud: $reference.');
      _pendingRequestId=null;
      _medicalRequestFile=null;
      _requestPatient.clear();
      _requestInviteEmail.clear();
      _requestIdentityEvidence.clear();
      _requestIdentitySuggestions={};
      _requestPatientVerified=false;
      _requestPatientStatus=null;
      _requestExams.clear();
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentityChecked=false;
      _requestHumanChecked=false;
      _requestPrescriber.clear();
      _requestDate.clear();
    });
    await _loadPendingRequests();
    await _loadOrders();
  }

  Future<void> _attachMedicalRequest() async {
    final lab = _labId;
    final file = _medicalRequestFile;
    final orderId = _attachToExistingOrder ? _requestOrderId : null;
    final patientId = _attachToExistingOrder ? null : _requireUuid(_requestPatient.text);
    if (lab == null || file == null ||
        (_attachToExistingOrder ? orderId == null : patientId == null || _requestExams.isEmpty) ||
        !_requestIdentityChecked || !_requestHumanChecked) {
      throw const AuthFailure('Completa la orden o el paciente y las prestaciones. Confirma la identidad y la revisión del PDF.');
    }
    final site = orderId == null
        ? await _chooseOrderSite(lab)
        : (proceed: true, siteId: null as String?);
    if (!site.proceed) return;
    final attached=await widget.api.silMainAttachMedicalRequest(
      labId: lab, orderId: orderId, patientId: patientId, siteId: site.siteId, examCodes: _requestExams.toList(),
      fileName: file.name, bytes: await file.readAsBytes(),
      prescriberName: _requestPrescriber.text,
      requestDate: _requestDate.text.trim(),
    );
    if (!mounted) return;
    final reference=(attached['request'] as Map?)?['documentReference'] as String?;
    setState(() {
      _notice=reference==null
        ? 'Solicitud registrada correctamente.'
        : 'Solicitud registrada. Identificador: $reference';
      _medicalRequestFile = null;
      _requestOrderId = null;
      _requestPatient.clear();
      _requestInviteEmail.clear();
      _requestIdentityEvidence.clear();
      _requestPatientVerified = false;
      _requestPatientStatus = null;
      _requestExams.clear();
      _requestPreviewNotice = null;
      _requestPreview = null;
      _requestIdentityChecked = false;
      _requestHumanChecked = false;
      _requestPrescriber.clear();
      _requestDate.clear();
    });
    await _loadOrders();
  }

  Future<void> _selectReportDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final first = DateTime(1900);
    final entered = DateTime.tryParse(_reportDate.text.trim());
    final date = await showDatePicker(
      context: context,
      initialDate: entered != null && !entered.isBefore(first) && !entered.isAfter(today)
          ? entered : today,
      firstDate: first,
      lastDate: today,
      confirmText: 'Usar fecha',
      cancelText: 'Cancelar',
    );
    if (date != null && mounted) {
      _reportDate.text = date.toIso8601String().split('T').first;
    }
  }

  Future<void> _attachReport() async {
    final lab=_labId,orderId=_uploadOrderId,file=_pdf;
    if(lab==null||orderId==null||file==null||
       !_externallyAuthorized||!_confirmedMatch){
      throw const AuthFailure('Selecciona orden y PDF, y confirma autorización y paciente.');
    }
    final order = _uploadChoices.where((row) => row['id'] == orderId).firstOrNull;
    final folio = order == null ? null : _folio(order);
    final date=DateTime.tryParse(_reportDate.text.trim());
    if(date==null||date.isAfter(DateTime.now())){
      throw const AuthFailure('Indica una fecha válida de autorización externa.');
    }
    await widget.api.silMainAttachReport(
      labId:lab,
      orderId:orderId,
      fileName:file.name,
      bytes:await file.readAsBytes(),
      authorizationReference:_reportReference.text,
      authorizedProfessionalName:_reportProfessional.text,
      externallyAuthorizedAt:date,
    );
    if(!mounted || lab != _labId) return;
    setState((){
      _selectUploadOrder(null);
      _uploadOrderResults.removeWhere((order) => order['id'] == orderId);
      _notice = 'Informe adjuntado correctamente. Quedó pendiente de revisión; aún no está publicado.';
      if (_canReview && folio != null) {
        _noticeAction = (label: 'Continuar a revisión interna', run: () {
          if (mounted && _labId == lab) _openReportReview(folio);
        });
      } else if (!_canReview) {
        _notice = 'Informe adjuntado correctamente. Un operador con permiso de revisión debe continuar.';
      }
    });
    await _loadOrders();
    if (mounted && lab == _labId && _uploadSearchLoaded) {
      await _searchUploadOrders(offset: _uploadOffset);
    }
  }

  Future<void> _downloadReportForReview() async {
    final lab=_labId,orderId=_reviewOrderId;
    if(lab==null||orderId==null){
      throw const AuthFailure('Selecciona un informe pendiente.');
    }
    final bytes=await widget.api.silMainDownloadReportForReview(
      labId:lab,orderId:orderId,
    );
    final pdf=XFile.fromData(bytes,
      name:'informe-pendiente-$orderId.pdf',mimeType:'application/pdf');
    await pdf.saveTo('informe-pendiente-$orderId.pdf');
    if(mounted)setState(()=>_reviewPdfDownloaded=true);
  }

  Future<void> _publishReport() async {
    final lab=_labId,orderId=_reviewOrderId;
    if(lab==null||orderId==null||
       !_reviewPdfDownloaded||!_reviewConfirmed){
      throw const AuthFailure('Selecciona el informe y confirma la revisión del informe.');
    }
    final response=await widget.api.silMainRequest(
      '/labs/$lab/orders/$orderId/report/publish',
      body:{'operatorReviewConfirmed':true},
    );
    if(mounted)setState((){
      _reviewOrderId=null;
      _reviewSelectedOrder=null;
      _reviewConfirmed=false;
      _reviewPdfDownloaded=false;
    });
    final message = switch (response['notification']) {
      'pending' => 'Informe publicado. Aviso de correo en cola; consulta el estado en el historial de la orden.',
      'accepted' => 'Informe publicado. El servidor de correo aceptó el aviso.',
      'failed' => 'Informe publicado. No se pudo confirmar el envío del aviso.',
      _ => 'Informe publicado en el portal del paciente.',
    };
    if (mounted && _labId == lab) {
      setState(() => _notice = message);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
    await _loadOrders();
    await _loadReviewPage(offset: _reviewOffset);
  }

  Widget _section(String title,String detail,IconData icon,List<Widget> children){
    return Card(
      clipBehavior:Clip.antiAlias,
      child:Padding(
        padding:const EdgeInsets.all(18),
        child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Row(children:[
            Container(
              padding:const EdgeInsets.all(9),
              decoration:BoxDecoration(
                color:ColoresVitalia.azulSuave,
                borderRadius:BorderRadius.circular(11),
              ),
              child:Icon(icon,color:ColoresVitalia.azul,size:22),
            ),
            const SizedBox(width:11),
            Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Semantics(
                header: true,
                child: Text(title,style:const TextStyle(fontSize:18,fontWeight:FontWeight.w800)),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height:5),
                Text(detail,style:const TextStyle(
                color:ColoresVitalia.textoSecundario,fontSize:14,height:1.4,
                )),
              ],
            ])),
          ]),
          const SizedBox(height:20),
          ...children,
        ]),
      ),
    );
  }

  Widget _field(TextEditingController ctrl,String label,{
    String? hint,int lines=1,String? identifier,ValueChanged<String>? onChanged,
    VoidCallback? onSearch,
  })=>Padding(
    padding:const EdgeInsets.only(bottom:11),
    child:Semantics(
      identifier:identifier,
      child:TextField(
        controller:ctrl,
        onChanged:onChanged,
        textInputAction:onSearch == null ? null : TextInputAction.search,
        onSubmitted:onSearch == null ? null : (_) => onSearch(),
        maxLines:lines,
        enabled:!_busy,
        decoration:InputDecoration(
          labelText:label,
          hintText:hint,
          border:const OutlineInputBorder(),
          isDense:true,
        ),
      ),
    ),
  );

  String _folio(Map<String,dynamic> order) =>
      'VH-${order['orderNumber'].toString().padLeft(6,'0')}';

  String _orderLabel(Map<String,dynamic> order) =>
      '${_folio(order)} · ${_status(order['status'])}';

  String _status(dynamic value)=>switch(value){
    'registered'=>'Orden registrada',
    'report_attached'=>'PDF en revisión',
    'report_published'=>'Informe publicado',
    _=>'Estado pendiente',
  };

  Widget _orderStatusLabel(dynamic status) {
    final (background, foreground) = switch (status) {
      'report_attached' => (const Color(0xFFFFF0D5), const Color(0xFF75430C)),
      'report_published' => (const Color(0xFFDFEFE8), const Color(0xFF145341)),
      _ => (ColoresVitalia.azulSuave, ColoresVitalia.azulActivo),
    };
    return DecoratedBox(
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(6)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(_status(status), style: TextStyle(
          fontSize: 12, color: foreground, fontWeight: FontWeight.w600,
        )),
      ),
    );
  }

  Widget _orderFilters() {
    void search() => _execute(
      () => _loadOrderPage(offset: 0, search: _orderSearch.text.trim()),
      showNotice: false,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _field(_orderSearch, 'Folio, nombre o correo del paciente',
          identifier: 'sil-order-search', onSearch: search),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : search,
              icon: const Icon(Icons.search),
              label: const Text('Buscar órdenes'),
            ),
            if (_activeOrderSearch.isNotEmpty || _orderStatus.isNotEmpty || _orderSite.isNotEmpty)
              TextButton(
                onPressed: _busy ? null : () {
                  _orderSearch.clear();
                  setState(() => _orderSite = '');
                  _execute(() => _loadOrderPage(offset: 0, search: '', status: ''), showNotice: false);
                },
                child: const Text('Limpiar filtros'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: DropdownButtonFormField<String>(
                key: ValueKey((_labId, _orderStatus)),
                initialValue: _orderStatus,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Estado de la orden'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('Todos los estados')),
                  for (final status in ['registered', 'report_attached', 'report_published'])
                    DropdownMenuItem(value: status, child: Text(_status(status))),
                ],
                onChanged: _busy ? null : (value) => _execute(
                  () => _loadOrderPage(offset: 0, status: value, search: _orderSearch.text.trim()),
                  showNotice: false,
                ),
              ),
            ),
            if (_operatorSites.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: _siteFilter(_orderSite, (value) {
                  setState(() => _orderSite = value);
                  search();
                }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _orderRow(Map<String, dynamic> order) => SilWorkbenchRow(
    icon: Icons.description_outlined,
    primary: Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(_folio(order), style: const TextStyle(fontWeight: FontWeight.w800)),
        _orderStatusLabel(order['status']),
      ],
    ),
    secondary: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (order['patientName'] case final String name) Text(name),
        Text([order['siteName'], for (final code in (order['examCodes'] as List? ?? []).whereType<String>())
          _catalog.where((item) => item.$1 == code).firstOrNull?.$2 ?? code]
            .whereType<String>().join(' · '),
          style: const TextStyle(color: ColoresVitalia.textoSecundario)),
      ],
    ),
    action: Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        TextButton(
          onPressed: _busy ? null : () => setState(() {
            _clinicalOrder = order;
            _activeSection = _StationSection.clinical;
          }),
          child: Text('Abrir ${_folio(order)}'),
        ),
        if (_canReview && _isReviewable(order))
          TextButton(
            onPressed: _busy ? null : () {
              setState(() {
                _setReviewSelection(order);
                _activeSection = _StationSection.review;
              });
              _execute(() => _loadReviewPage(offset: 0), showNotice: false);
            },
            child: const Text('Revisar informe'),
          ),
      ],
    ),
  );

  Widget _ordersPanel({bool recent = false}){
    final list = recent ? _orders.take(3) : _orderPage;
    return _section(
      recent ? 'Órdenes recientes' : 'Órdenes del laboratorio',
      '',
      Icons.assignment_outlined,
      [
        if (!recent) ...[
          if (_ordersPatient case final patient?)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: InputChip(
                label: Text(_patientName(patient)),
                onDeleted: _busy ? null : () => _showPatientOrders(null),
              ),
            ),
          _orderFilters(),
          const SizedBox(height: 12),
        ],
        if (!recent && (_orderOffset > 0 || _moreOrders))
          Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            OutlinedButton(
              onPressed: _busy || _orderOffset == 0 ? null : () => _execute(
                () => _loadOrderPage(offset: _orderOffset - _orderPageSize),
                showNotice: false,
              ),
              child: const Text('Órdenes anteriores'),
            ),
            Text('Página ${_orderOffset ~/ _orderPageSize + 1}'),
            OutlinedButton(
              onPressed: _busy || !_moreOrders || _orderOffset >= 10000 ? null : () => _execute(
                () => _loadOrderPage(offset: _orderOffset + _orderPageSize),
                showNotice: false,
              ),
              child: const Text('Órdenes siguientes'),
            ),
          ]),
        if (list.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: OperatorNextStep(
              icon: Icons.assignment_outlined,
              title: 'No hay órdenes para mostrar',
              message: recent
                  ? 'Todavía no aparecen órdenes recientes en este laboratorio. Al completar una solicitud, podrás consultarla aquí.'
                  : 'No hay órdenes que coincidan con los filtros. Prueba otra búsqueda o comienza recibiendo una solicitud médica.',
              action: OutlinedButton.icon(
                onPressed: _busy ? null : () => _openSection(_StationSection.requests),
                icon: const Icon(Icons.note_add_outlined),
                label: const Text('Recibir una solicitud'),
              ),
            ),
          )
        else
          for (final order in list) _orderRow(order),
        if (!recent)
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _execute(_loadLabs, showNotice: false),
            icon: const Icon(Icons.refresh),
            label: const Text('Actualizar estación'),
          ),
      ],
    );
  }

  Future<void> _adminEditor({
    required String title,
    required String label,
    required String submitLabel,
    required TextEditingController controller,
    required Future<void> Function() submit,
    String? instruction,
    TextInputType? keyboardType,
  }) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (instruction != null) ...[
                Text(instruction),
                const SizedBox(height: 14),
              ],
              TextField(
                autofocus: true,
                controller: controller,
                keyboardType: keyboardType,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(labelText: label),
                onSubmitted: (_) => Navigator.of(dialogContext).pop(true),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(submitLabel),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (accepted == true) await _execute(submit);
  }

  Widget _laboratoryDirectory() {
    final active = _labs.where((lab) => lab['active'] == true).length;
    final selected = _labs.where((lab) => lab['id'] == _labId).firstOrNull;
    final selectedName = selected?['displayName'] as String? ?? 'Sin laboratorio';
    final labList = SilWorkspaceSurface(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Laboratorios registrados',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Text(
                  _labs.length.toString() + ' en total',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: ColoresVitalia.textoSecundario,
                  ),
                ),
              ],
            ),
          ),
          if (_labs.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(_busy
                  ? 'Cargando laboratorios…'
                  : 'Registra un laboratorio para comenzar.'),
            ),
          for (final lab in _labs) ...[
            const Divider(height: 1),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20, vertical: 12),
              leading: DecoratedBox(
                decoration: BoxDecoration(
                  color: ColoresVitalia.azulSuave,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Padding(
                  padding: EdgeInsets.all(12),
                  child: Icon(Icons.apartment_outlined,
                      color: ColoresVitalia.azul),
                ),
              ),
              selected: lab['id'] == _labId,
              selectedTileColor: ColoresVitalia.azulSuave,
              title: Text(
                lab['displayName'] as String,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(lab['active'] == true
                  ? 'Laboratorio activo'
                  : 'Laboratorio inactivo'),
              trailing: lab['id'] == _labId
                  ? const Tooltip(
                      message: 'Laboratorio seleccionado',
                      child: Icon(Icons.check_circle,
                          color: ColoresVitalia.verde),
                    )
                  : const Icon(Icons.chevron_right),
              onTap: _busy || lab['id'] == _labId
                  ? null
                  : () => _selectLab(lab['id'] as String),
            ),
          ],
        ],
      ),
    );
    final shortcuts = SilWorkspaceSurface(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Accesos de administración',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          Text('Laboratorio seleccionado: ' + selectedName,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: ColoresVitalia.textoSecundario)),
          const SizedBox(height: 16),
          SilAdminQuickAction(
            icon: Icons.location_on_outlined,
            title: 'Administrar sedes',
            description: 'Ubicaciones y datos de contacto',
            onTap: _labId == null || _busy ? null
                : () => setState(() => _adminSection = _AdminSection.sites),
          ),
          const SizedBox(height: 10),
          SilAdminQuickAction(
            icon: Icons.people_alt_outlined,
            title: 'Gestionar operadores',
            description: 'Cuentas, permisos y sedes asignadas',
            onTap: _labId == null || _busy ? null
                : () => setState(() => _adminSection = _AdminSection.operators),
          ),
          const SizedBox(height: 10),
          SilAdminQuickAction(
            icon: Icons.insights_outlined,
            title: 'Revisar actividad',
            description: 'Monitoreo y auditoría administrativa',
            onTap: _labId == null || _busy ? null
                : () => setState(() => _adminSection = _AdminSection.activity),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          title: 'Administración de laboratorios',
          description: 'Selecciona una institución para gestionar sus sedes y personal.',
          actions: [
            FilledButton.icon(
              onPressed: _busy ? null : () => _adminEditor(
                title: 'Registrar laboratorio',
                label: 'Nombre del laboratorio',
                submitLabel: 'Registrar laboratorio',
                controller: _name,
                submit: _createLab,
              ),
              icon: const Icon(Icons.add_business_outlined),
              label: const Text('Registrar laboratorio'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        SilAdminMetrics(metrics: [
          SilAdminMetric(label: 'Laboratorios', value: _labs.length.toString(),
              icon: Icons.business_outlined, detail: 'Instituciones registradas'),
          SilAdminMetric(label: 'Activos', value: active.toString(),
              icon: Icons.verified_outlined, detail: 'Disponibles para operar'),
          SilAdminMetric(label: 'Operadores activos',
              value: _labId == null || !_staffLoaded ? '—' :
                _labStaff.where((member) => member['active'] == true).length.toString(),
              icon: Icons.badge_outlined, detail: 'En el laboratorio seleccionado'),
        ]),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, dimensions) {
            if (dimensions.maxWidth < 960) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  labList,
                  const SizedBox(height: 14),
                  shortcuts,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: labList),
                const SizedBox(width: 18),
                SizedBox(width: 330, child: shortcuts),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _staffRow(Map<String, dynamic> member, {required bool wide}) {
    final active = member['active'] == true;
    final canReview = member['canReviewReports'] == true;
    final email = Text(
      member['email'] as String,
      style: const TextStyle(fontWeight: FontWeight.w700),
    );
    final accountState = SilWorkspaceStatus(
      label: active ? 'Activa' : 'Desactivada',
      positive: active,
    );
    final reviewState = SilWorkspaceStatus(
      label: active && canReview ? 'Autorizada' : 'Sin autorización',
      positive: active && canReview,
    );
    final accessAction = PopupMenuButton<bool>(
      tooltip: 'Administrar acceso al laboratorio',
      enabled: !_busy,
      onSelected: (enabled) => _confirmStaffMembership(
        member['accountId'] as String,
        member['email'] as String,
        enabled,
      ),
      itemBuilder: (_) => [
        PopupMenuItem<bool>(
          value: !active,
          child: Text(active ? 'Suspender acceso' : 'Reactivar acceso'),
        ),
      ],
      icon: const Icon(Icons.more_horiz),
    );
    final siteMode = member['siteAccessMode'] == 'selected';
    final siteCount = (member['siteIds'] as List? ?? []).length;
    final siteLabel = Text(siteMode
        ? '$siteCount sedes autorizadas' : 'Todas las sedes',
      style: Theme.of(context).textTheme.bodySmall);
    final sitesAction = OutlinedButton.icon(
      onPressed: _busy ? null : () => _manageOperator(member: member),
      icon: const Icon(Icons.location_on_outlined),
      label: const Text('Asignar sedes'),
    );
    final action = OutlinedButton.icon(
      onPressed: _busy || !active
          ? null
          : () => _setReviewPermission(
              member['accountId'] as String,
              member['email'] as String,
              !canReview,
            ),
      icon: Icon(
        canReview
            ? Icons.remove_moderator_outlined
            : Icons.verified_user_outlined,
      ),
      label: Text(
        canReview ? 'Retirar permiso de revisión' : 'Autorizar revisión',
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: wide
          ? Row(
              children: [
                Expanded(flex: 4, child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [email,const SizedBox(height: 4),siteLabel],
                )),
                Expanded(
                  flex: 2,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: accountState,
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: reviewState,
                  ),
                ),
                Flexible(
                  flex: 4,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      runSpacing: 4,
                      children: [sitesAction, action, accessAction],
                    ),
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                email,
                const SizedBox(height: 4),
                siteLabel,
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    accountState,
                    SilWorkspaceStatus(
                      label: active && canReview
                          ? 'Revisión autorizada'
                          : 'Sin permiso de revisión',
                      positive: active && canReview,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [sitesAction, action, accessAction],
                ),
              ],
            ),
    );
  }

  String _adminHistoryLabel(String value) => switch (value) {
    'pending' => 'Pendiente',
    'activated' => 'Activada',
    'revoked' => 'Revocada',
    'expired' => 'Vencida',
    'laboratory_created' => 'Laboratorio creado',
    'operator_invited' => 'Operador invitado',
    'operator_activated' => 'Operador activado',
    'operator_invitation_revoked' => 'Invitación de operador revocada',
    'site_created' => 'Sede creada',
    'site_updated' => 'Sede actualizada',
    'site_activated' => 'Sede activada',
    'site_deactivated' => 'Sede desactivada',
    'staff_granted' => 'Operador vinculado',
    'operator_review_permission_changed' => 'Permiso de revisión modificado',
    'operator_membership_disabled' => 'Operador suspendido',
    'operator_membership_enabled' => 'Operador reactivado',
    'operator_sites_changed' => 'Sedes asignadas al operador',
    _ => value,
  };

  Future<void> _showAdminHistory({required bool invitations}) async {
    final lab = _labId;
    if (lab == null) return;
    final endpoint = invitations ? 'operator-invitations' : 'administrative-audit';
    final collection = invitations ? 'invitations' : 'events';
    const size = 20;
    var offset = 0;
    var action = '';
    var actor = '';
    var days = 0;
    var actorDraft = '';
    var resetCount = 0;
    final auditActions = <String>['laboratory_created','operator_invited','operator_activated','staff_granted','operator_review_permission_changed','operator_membership_disabled','operator_membership_enabled','operator_invitation_revoked','site_created','site_updated','site_activated','site_deactivated','operator_sites_changed'];

    Future<Map<String, dynamic>> load() {
      final query = Uri(queryParameters: {
        'limit': '$size', 'offset': '$offset',
        if (!invitations && action.isNotEmpty) 'action': action,
        if (!invitations && actor.isNotEmpty) 'actor': actor,
        if (!invitations && days > 0) 'days': '$days',
      }).query;
      return widget.api.silMainRequest('/labs/$lab/$endpoint?$query');
    }

    var page = load();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(invitations ? 'Invitaciones de operadores' : 'Auditoría administrativa'),
          scrollable: true,
          content: SizedBox(
            width: invitations ? 630 : 850,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!invitations) ...[
                  const Text('Consulta los cambios administrativos del laboratorio. Los filtros se aplican a todo el historial.'),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 12, runSpacing: 10,
                    children: [
                      SizedBox(width: 310, child: DropdownButtonFormField<String>(
                        key: ValueKey(('audit-action', resetCount)),
                        initialValue: action,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Tipo de evento'),
                        items: [
                          const DropdownMenuItem(value: '', child: Text('Todos los eventos')),
                          for (final code in auditActions)
                            DropdownMenuItem(value: code, child: Text(_adminHistoryLabel(code),
                              overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (value) => update(() {
                          action = value ?? ''; offset = 0; page = load();
                        }),
                      )),
                      SizedBox(width: 190, child: DropdownButtonFormField<int>(
                        key: ValueKey(('audit-days', resetCount)),
                        initialValue: days,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Período'),
                        items: const [
                          DropdownMenuItem(value: 0, child: Text('Todo el historial')),
                          DropdownMenuItem(value: 7, child: Text('Últimos 7 días')),
                          DropdownMenuItem(value: 30, child: Text('Últimos 30 días')),
                          DropdownMenuItem(value: 90, child: Text('Últimos 90 días')),
                        ],
                        onChanged: (value) => update(() {
                          days = value ?? 0; offset = 0; page = load();
                        }),
                      )),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    key: ValueKey(('audit-actor', resetCount)),
                    initialValue: actorDraft,
                    maxLength: 254,
                    decoration: const InputDecoration(labelText: 'Correo del responsable',
                      prefixIcon: Icon(Icons.search), counterText: ''),
                    onChanged: (value) => actorDraft = value,
                    onFieldSubmitted: (_) => update(() {
                      actor = actorDraft.trim(); offset = 0; page = load();
                    }),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.tonalIcon(
                      onPressed: () => update(() {
                        actor = actorDraft.trim(); offset = 0; page = load();
                      }),
                      icon: const Icon(Icons.search),
                      label: const Text('Buscar eventos'),
                    ),
                    TextButton(
                      onPressed: () => update(() {
                        actor = ''; actorDraft = ''; action = ''; days = 0;
                        resetCount++; offset = 0; page = load();
                      }),
                      child: const Text('Restablecer filtros'),
                    ),
                  ]),
                  const Divider(height: 28),
                ],
                FutureBuilder<Map<String, dynamic>>(
              future: page,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator(semanticsLabel: 'Cargando historial');
                }
                if (snapshot.hasError) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(switch (snapshot.error) {
                        AuthFailure(:final message) => message,
                        _ => 'No se pudo completar la operación.',
                      }),
                      TextButton(
                        onPressed: () => update(() => page = load()),
                        child: const Text('Actualizar historial'),
                      ),
                    ],
                  );
                }
                final data = snapshot.data!;
                final rows = (data[collection] as List).cast<Map>();
                String date(Object? value) {
                  final parsed = DateTime.tryParse(value?.toString() ?? '');
                  if (parsed == null) return '—';
                  final local = parsed.toLocal();
                  String two(int value) => value.toString().padLeft(2, '0');
                  return '${two(local.day)}/${two(local.month)}/${local.year}'
                      ' · ${two(local.hour)}:${two(local.minute)}';
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          '${rows.length} registros · Página ${offset ~/ size + 1}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    ),
                    if (rows.isEmpty) Text(invitations
                        ? 'No hay registros en esta página.'
                        : 'No hay eventos que coincidan con los filtros.'),
                    for (final row in rows)
                      Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          leading: CircleAvatar(
                            backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                            child: Icon(
                              invitations ? Icons.mark_email_read_outlined
                                  : Icons.history_toggle_off_outlined,
                              color: Theme.of(context).colorScheme.onPrimaryContainer,
                            ),
                          ),
                          title: Text(invitations
                              ? row['email'] as String
                              : _adminHistoryLabel(row['action'] as String),
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 5),
                              if (invitations)
                                Text('${_adminHistoryLabel(row['status'] as String)}'
                                    ' · Vence ${date(row['expiresAt'])}')
                              else ...[
                                Text('Responsable: ${row['actorEmail'] ?? '—'}'),
                                const SizedBox(height: 3),
                                Text('Fecha: ${date(row['createdAt'])}'),
                                if (row['targetLabel'] is String) ...[
                                  const SizedBox(height: 4),
                                  Text("${row['targetKind'] == 'site' ? 'Sede' : 'Operador'}: ${row['targetLabel']}"),
                                ],
                                if (row['reviewEnabled'] is bool)
                                  Text(row['reviewEnabled'] == true
                                    ? 'Revisión y publicación habilitadas'
                                    : 'Revisión y publicación deshabilitadas'),
                              ],
                            ],
                          ),
                          trailing: invitations && row['status'] == 'pending'
                            ? TextButton(
                                onPressed: () async {
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (confirmationContext) => AlertDialog(
                                      title: const Text('Revocar invitación'),
                                      content: Text(
                                        'El código de ${row['email']} dejará de funcionar.',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(confirmationContext, false),
                                          child: const Text('Cancelar'),
                                        ),
                                        FilledButton(
                                          onPressed: () => Navigator.pop(confirmationContext, true),
                                          child: const Text('Revocar'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true || !context.mounted) return;
                                  update(() {
                                    page = widget.api.silMainRequest(
                                      '/labs/$lab/operator-invitations/revoke',
                                      body: {'invitationId': row['id']},
                                    ).then((_) => load());
                                  });
                                },
                                child: const Text('Revocar'),
                              )
                            : null,
                        ),
                      ),
                    if (offset > 0 || data['hasMore'] == true)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: offset == 0 ? null : () => update(() {
                              offset -= size;
                              page = load();
                            }),
                            child: const Text('Anterior'),
                          ),
                          TextButton(
                            onPressed: data['hasMore'] != true || offset >= 10000
                                ? null : () => update(() {
                                  offset += size;
                                  page = load();
                                }),
                            child: const Text('Siguiente'),
                          ),
                        ],
                      ),
                  ],
                );
              },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cerrar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _staffDirectory() {
    final active = _labStaff.where((member) => member['active'] == true).length;
    final reviewers = _labStaff.where((member) =>
        member['active'] == true && member['canReviewReports'] == true).length;
    final limited = _labStaff.where((member) =>
        member['active'] == true && member['siteAccessMode'] == 'selected').length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          title: 'Directorio de operadores',
          description: 'Administra el acceso del personal y sus sedes autorizadas.',
          actions: [
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _showAdminHistory(invitations: true),
              icon: const Icon(Icons.mail_outline),
              label: const Text('Ver invitaciones'),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _manageOperator(),
              icon: const Icon(Icons.person_add_alt_1_outlined),
              label: const Text('Agregar operador'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SilWorkspaceSurface(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: LayoutBuilder(builder: (context, bounds) {
            final label = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Laboratorio', style:
                  Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: ColoresVitalia.textoSecundario)),
                const SizedBox(height: 4),
                _labSelector(),
              ],
            );
            final refresh = OutlinedButton.icon(
              onPressed: _busy ? null :
                  () => _execute(_loadStaff, showNotice: false),
              icon: const Icon(Icons.refresh),
              label: const Text('Actualizar operadores'),
            );
            if (bounds.maxWidth < 630) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  label,
                  const SizedBox(height: 12),
                  Align(alignment: Alignment.centerLeft, child: refresh),
                ],
              );
            }
            return Row(children: [
              Expanded(child: label),
              const SizedBox(width: 12),
              refresh,
            ]);
          }),
        ),
        const SizedBox(height: 16),
        SilAdminMetrics(metrics: [
          SilAdminMetric(label: 'Operadores asociados',
            value: _staffLoaded ? _labStaff.length.toString() : '—',
            icon: Icons.groups_outlined, detail: 'Cuentas vinculadas'),
          SilAdminMetric(label: 'Con acceso activo',
            value: _staffLoaded ? active.toString() : '—',
            icon: Icons.verified_user_outlined, detail: 'Habilitados para trabajar'),
          SilAdminMetric(label: 'Asignados a sedes',
            value: _staffLoaded ? limited.toString() : '—',
            icon: Icons.hub_outlined, detail: 'Con alcance restringido'),
        ]),
        const SizedBox(height: 16),
        SilWorkspaceSurface(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 840 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 17;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Personal del laboratorio',
                          style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        Text(
                          _staffLoaded
                              ? active.toString() + ' activos · ' +
                                  reviewers.toString() + ' autorizados para revisar'
                              : 'Consulta el estado del equipo',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: ColoresVitalia.textoSecundario),
                        ),
                      ],
                    ),
                  ),
                  if (_labStaff.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(!_staffLoaded
                          ? (_busy ? 'Cargando operadores…'
                              : 'Actualiza para consultar el personal.')
                          : 'Todavía no hay operadores vinculados a este laboratorio.'),
                    ),
                  if (_labStaff.isNotEmpty && wide)
                    ColoredBox(
                      color: ColoresVitalia.fondoAzul,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: DefaultTextStyle.merge(
                          style: const TextStyle(fontWeight: FontWeight.w700),
                          child: const Row(
                            children: [
                              Expanded(flex: 4, child: Text('Cuenta')),
                              Expanded(flex: 2, child: Text('Estado')),
                              Expanded(flex: 3, child: Text('Revisión de informes')),
                              Expanded(
                                flex: 4,
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: Text('Permisos'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  for (final (index, member) in _labStaff.indexed) ...[
                    if (index > 0 || wide) const Divider(height: 1),
                    _staffRow(member, wide: wide),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  bool _validAdmissionEmail(String email) =>
      email.length <= 254 && RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email);

  Widget _identityMethod(bool existing, ValueChanged<bool> onChanged) =>
      DropdownButtonFormField<bool>(
        initialValue: existing, isExpanded: true,
        decoration: const InputDecoration(labelText: 'Método de verificación'),
        items: const [
          DropdownMenuItem(value: false, child: Text('Documento de identidad revisado presencialmente')),
          DropdownMenuItem(value: true, child: Text('Registro interno de verificación')),
        ],
        onChanged: _busy ? null : (value) => onChanged(value ?? false),
      );

  Future<void> _redeemPatientLink() async {
    final lab = _labId;
    if (lab == null) return;
    var code = '';
    var reference = '';
    var existing = false;
    var confirmed = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Vincular cuenta existente'),
          scrollable: true,
          content: SizedBox(
            width: 480,
            child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('1. Pide al paciente iniciar sesión y abrir Mi cuenta → Vincular mi cuenta → Generar código.'),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (value) => update(() { code = value.trim(); confirmed = false; }),
                  autocorrect: false, enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'Código de vinculación',
                    helperText: 'Código del portal, válido durante 15 minutos.', helperMaxLines: 2),
                ),
                const SizedBox(height: 16),
                const Text('2. Comprueba la identidad de la persona.'),
                const SizedBox(height: 8),
                _identityMethod(existing, (value) => update(() {
                  existing = value; confirmed = false; reference = '';
                })),
                const SizedBox(height: 10),
                if (existing)
                  TextFormField(key: const ValueKey('link-external-record'),
                    initialValue: reference, maxLength: 150,
                    onChanged: (value) => update(() { reference = value.trim(); confirmed = false; }),
                    decoration: const InputDecoration(labelText: 'Folio del registro interno',
                      helperText: 'Solo si ya existe. No ingreses RUT ni datos clínicos.', helperMaxLines: 2),
                  )
                else
                  const Text('Vitalia genera el folio de vinculación automáticamente.'),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero, value: confirmed,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Confirmo que verifiqué la identidad.'),
                  subtitle: const Text('El correo o el código por sí solos no acreditan identidad.'),
                  onChanged: (value) => update(() => confirmed = value ?? false),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancelar')),
            FilledButton(
              onPressed: !confirmed || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(code) ||
                  (existing && (reference.length < 6 || reference.length > 150))
                  ? null : () => Navigator.pop(dialogContext, true),
              child: const Text('Vincular cuenta'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || accepted != true || _labId != lab) return;
    await _execute(() async {
      Map<String,dynamic> result;
      try {
        result = await widget.api.silMainRequest('/labs/$lab/patient-link-code', body: {
          'code': code, 'identityConfirmed': true,
          if (existing) 'identityReference': reference
          else 'identityMethod': 'in_person_document',
        });
      } on AuthFailure catch (error) {
        if (error.status == 404) {
          throw const AuthFailure('El código venció, se utilizó o no es válido. Solicita uno nuevo al paciente.');
        }
        if (error.status == 409) {
          throw const AuthFailure('La cuenta ya está vinculada o cambió de estado. Revisa el directorio.');
        }
        rethrow;
      }
      await _loadPatients(offset: 0);
      if (mounted && _labId == lab) {
        setState(() => _notice = 'Cuenta vinculada correctamente. Registro: ${result['identityReference'] ?? reference}');
      }
    }, showNotice: false);
  }

  Future<void> _checkPatientActivation() async {
    final lab = _labId;
    final email = _invitedPatientEmail.text.trim().toLowerCase();
    if (lab == null || !_validAdmissionEmail(email)) {
      throw const AuthFailure('Ingresa un correo electrónico válido.');
    }
    final query = Uri(queryParameters: {'email': email}).query;
    final data = await widget.api.silMainRequest('/labs/$lab/patient-invitations/status?$query');
    if (!mounted || lab != _labId || _invitedPatientEmail.text.trim().toLowerCase() != email) return;
    final expires = DateTime.tryParse(data['expiresAt']?.toString() ?? '')?.toLocal();
    final expiryText = expires == null ? '' : ' Vence el ${expires.day}/${expires.month}/${expires.year}.';
    setState(() => _patientInviteStatus = switch (data['status']) {
      'active' => 'Cuenta activa y vinculada. Ya puedes registrar una orden.',
      'pending' => 'Invitación pendiente de activación.$expiryText',
      'expired' => 'Invitación vencida. Verifica la identidad y emite otra.',
      'used' => 'Invitación utilizada, pero la cuenta no está activa en este laboratorio.',
      _ => 'No hay invitación registrada en este laboratorio. Si ya tiene cuenta, utiliza Vincular cuenta existente.',
    });
    if (data['status'] == 'active') await _loadPatients(offset: 0, search: email);
  }

  Widget _patientLink() => _section(
    'Nueva admisión',
    'Para personas sin cuenta. No necesitas una orden médica; la persona activará su acceso y creará su contraseña.',
    Icons.person_add_alt_1_outlined, [
      if (_preadmissionEnabled) ...[
        FilledButton.tonalIcon(
          onPressed: _busy ? null : _openPreadmissions,
          icon: const Icon(Icons.contact_page_outlined),
          label: const Text('Registrar ficha antes de la activación'),
        ),
        const SizedBox(height: 12),
      ],
      _field(_invitedPatientEmail, 'Correo electrónico del paciente',
          onChanged: (_) => setState(() {
            _verifiedPatient = false;
            _patientInviteStatus = null;
          })),
      _identityMethod(_useAdmissionRecord, (value) => setState(() {
        _useAdmissionRecord = value; _verifiedPatient = false; _evidence.clear();
      })),
      const SizedBox(height: 10),
      if (_useAdmissionRecord)
        _field(_evidence, 'Folio del registro interno',
          onChanged: (_) => setState(() => _verifiedPatient = false))
      else
        const Text('Vitalia generará el folio de admisión automáticamente al confirmar la identidad.'),
      const SizedBox(height: 8),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: _verifiedPatient,
        onChanged: _busy ? null : (value) =>
          setState(() => _verifiedPatient = value ?? false),
        title: const Text('Confirmo que verifiqué la identidad.'),
        subtitle: Text(_useAdmissionRecord
          ? 'Revisé el registro interno indicado.'
          : 'Revisé presencialmente el documento. No se guarda el número de documento.'),
        controlAffinity: ListTileControlAffinity.leading,
      ),
      FilledButton.icon(
        onPressed: _busy || !_verifiedPatient ||
            (_useAdmissionRecord && (_evidence.text.trim().length < 6 || _evidence.text.trim().length > 150)) ||
            !_validAdmissionEmail(_invitedPatientEmail.text.trim())
            ? null : () => _execute(() => _invitePatient(), showNotice: false),
        icon: const Icon(Icons.mark_email_read_outlined),
        label: const Text('Registrar y enviar invitación'),
      ),
      const SizedBox(height: 12),
      if (_patientInviteStatus != null) ...[
        OperatorNextStep(
          icon: Icons.mark_email_read_outlined,
          title: 'Estado de la invitación',
          message: _patientInviteStatus!,
          accent: OperatorPalette.teal,
          background: ColoresVitalia.verdeSuave,
        ),
        const SizedBox(height: 12),
      ],
      OutlinedButton.icon(
        onPressed: _busy || !_validAdmissionEmail(_invitedPatientEmail.text.trim()) ? null : () => _execute(_checkPatientActivation, showNotice: false),
        icon: const Icon(Icons.person_search_outlined),
        label: const Text('Consultar estado de activación'),
      ),

    ],
  );

  Future<void> _openPreadmissions() async {
    final lab = _labId;
    if (lab == null || _busy || !_preadmissionEnabled) return;
    await _execute(() async {
      if (!mounted || _labId != lab) return;
      await showDialog<void>(
        context: context, barrierDismissible: false,
        builder: (_) => _PreadmissionDialog(api: widget.api, lab: lab, onExpired: widget.onExpired),
      );
      if (mounted && _labId == lab) await _loadPatients(offset: 0);
    }, showNotice: false);
  }

  Widget _newOrder() => _section(
    'Crear orden sin derivación PDF',
    'Usa esta opción solo cuando corresponda al procedimiento del laboratorio. Si recibiste una solicitud médica, comienza en «Recibir solicitud». Si el laboratorio aún no tiene sedes activas, la orden puede quedar sin sede.',
    Icons.note_add_outlined, [
      const OperatorNextStep(
        title: 'Antes de registrar la orden',
        message: 'Selecciona una cuenta activa del laboratorio y verifica las prestaciones solicitadas. Nunca necesitas copiar un identificador técnico.',
      ),
      const SizedBox(height: 13),
      OutlinedButton.icon(
        onPressed: _busy || _labId == null ? null : _chooseOrderPatient,
        icon: const Icon(Icons.person_search_outlined),
        label: Text(_manualPatient == null
            ? 'Buscar y seleccionar paciente'
            : 'Cambiar paciente'),
      ),
      const SizedBox(height: 11),
      if (_manualPatient == null)
        const Text(
          'Busca por nombre o correo entre todos los pacientes activos del '
          'laboratorio. La búsqueda muestra hasta 20 resultados por página.',
        )
      else
        Container(
          decoration: BoxDecoration(
            color: ColoresVitalia.fondoAzul,
            borderRadius: BorderRadius.circular(10),
          ),
          child: ListTile(
            leading: const Icon(Icons.check_circle_outline),
            title: Text(_patientName(_manualPatient!)),
            subtitle: _patientName(_manualPatient!) ==
                    (_manualPatient!['email'] as String?)
                ? null
                : Text(_manualPatient!['email'] as String? ?? ''),
            trailing: IconButton(
              tooltip: 'Quitar paciente seleccionado',
              onPressed: _busy ? null : () =>
                  setState(() => _manualPatient = null),
              icon: const Icon(Icons.close),
            ),
          ),
        ),
      const SizedBox(height: 14),
      const Text('Seleccionar exámenes',
          style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 7),
      Wrap(spacing: 7, runSpacing: 4, children: [
        for (final (code, label) in _catalog)
          FilterChip(
            label: Text(label),
            selected: _codes.contains(code),
            onSelected: _busy ? null : (selected) => setState(() {
              if (selected) {
                _codes.add(code);
              } else {
                _codes.remove(code);
              }
            }),
          ),
      ]),
      const SizedBox(height: 14),
      FilledButton.icon(
        onPressed: _busy || _manualPatient == null || _codes.isEmpty
            ? null
            : () => _execute(_createOrder, showNotice: false),
        icon: const Icon(Icons.add_circle_outline),
        label: const Text('Registrar orden'),
      ),
    ],
  );

  Widget _requestExtractionSummary() {
    final preview = _requestPreview;
    final readable = preview?['state'] == 'text_ready';
    final fields = <(String, Object?)>[
      ('Nombre completo', _requestIdentitySuggestions['fullName']),
      ('RUT/RUN', _requestIdentitySuggestions['identifier']),
      ('Fecha de nacimiento', _requestIdentitySuggestions['birthDate']),
      ('Correo', _requestIdentitySuggestions['email']),
      ('Teléfono (opcional)', _requestIdentitySuggestions['phone']),
      ('Sexo (opcional)', _requestIdentitySuggestions['sex']),
      ('Profesional solicitante', preview?['suggestedPrescriberName']),
      ('Fecha de solicitud', preview?['suggestedRequestDate']),
    ];
    bool present(Object? value) => value is String && value.trim().isNotEmpty;
    final missing = fields.where((field) => !present(field.$2))
        .map((field) => field.$1).toList();
    final identityCount = fields.take(6).where((field) => present(field.$2)).length;
    final examCodes = (preview?['suggestedExams'] as List? ?? [])
        .whereType<Map>().map((entry) => entry['code'])
        .whereType<String>().toSet();
    final exams = _catalog.where((entry) => examCodes.contains(entry.$1))
        .map((entry) => entry.$2).toList();
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: readable ? ColoresVitalia.azulSuave : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(readable ? Icons.check_circle_outline : Icons.info_outline,
                color: readable ? scheme.primary : scheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(child: Text(
                readable ? 'Documento procesado' :
                  preview == null ? 'No se pudo leer el PDF' : 'Lectura sin texto utilizable',
                style: Theme.of(context).textTheme.titleMedium,
              )),
            ]),
            const SizedBox(height: 6),
            if (readable) ...[
              Text(exams.length == 1 ? '1 examen identificado.' :
                '${exams.length} exámenes identificados.'),
              if (exams.isNotEmpty) Text(exams.join(' · ')),
              const SizedBox(height: 6),
              Text(identityCount == 0
                ? 'No se encontraron datos identificatorios del paciente.'
                : '$identityCount de 6 datos identificatorios encontrados.'),
              if (missing.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('No detectados: ${missing.join(', ')}.'),
                if (!present(preview?['suggestedRequestDate']))
                  const Text('La fecha de hoy es una sugerencia, no un dato del PDF.'),
              ],
              if (exams.isEmpty)
                const Text('Selecciona las prestaciones manualmente.'),
              const SizedBox(height: 6),
              const Text('Continúa identificando al paciente y coteja los datos con el PDF antes de crear la orden.'),
            ] else
              Text(_requestPreviewNotice!),
          ],
        ),
      ),
    );
  }

  bool get _hasRequestDocument =>
      _medicalRequestFile != null || _pendingRequestId != null;

  bool get _hasRequestPatient => _attachToExistingOrder
      ? _requestOrderId != null
      : _requestPatient.text.isNotEmpty;

  Widget _requestGuide({required bool expanded}) {
    final documentReady = _hasRequestDocument;
    final patientReady = _hasRequestPatient;
    final reviewed =
        _requestIdentityChecked &&
        _requestHumanChecked &&
        (_attachToExistingOrder || _requestExams.isNotEmpty);
    final current = !documentReady
        ? 0
        : !patientReady
        ? 1
        : !reviewed
        ? 2
        : 3;
    const stages = [
      'Documento de origen',
      'Identificar paciente',
      'Revisar exámenes',
      'Crear orden',
    ];
    final guide = TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Guía postanalítica'),
              scrollable: true,
              content: SizedBox(
                width: 540,
                child: SilWorkspaceProcessPath(initialStep: switch (current) {
                  0 => 0,
                  1 || 2 => 1,
                  _ => 2,
                }),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cerrar'),
                ),
              ],
            ),
          ),
          child: const Text('Ver guía'),
        );

    if (!expanded) {
      return Wrap(
        spacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SilWorkspaceStatus(
            label: 'Paso ${current + 1} de ${stages.length}',
            positive: true,
          ),
          Semantics(liveRegion: true, child: Text(stages[current])),
          guide,
        ],
      );
    }
    return SilWorkspaceSurface(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              'Paso ${current + 1} de ${stages.length}',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(height: 14),
          for (final (index, stage) in stages.indexed)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              decoration: BoxDecoration(
                color: index == current
                    ? const Color(0xFFD8EDCA)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  if (index < current)
                    const Icon(Icons.check_circle_outline, size: 19)
                  else
                    SizedBox(
                      width: 19,
                      child: Text('${index + 1}', textAlign: TextAlign.center),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      stage,
                      style: TextStyle(
                        fontWeight: index == current ? FontWeight.w800 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          guide,
        ],
      ),
    );
  }

  Widget _requestIntake() => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 740;
      final progress = _requestGuide(expanded: wide);
      final form = _requestForm();
      if (wide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 240, child: progress),
            const SizedBox(width: 24),
            Expanded(child: form),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [progress, const SizedBox(height: 14), form],
      );
    },
  );

  Widget _requestForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _section(
        'Documento de origen',
        'Carga la solicitud médica o recupera una derivación pendiente para continuar.',
        Icons.description_outlined,
        [
          if (_medicalRequestFile != null)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: Text(_medicalRequestFile!.name),
              subtitle: const Text('PDF seleccionado'),
            ),
          if (!_hasRequestDocument)
            FilledButton.icon(
              onPressed: _busy ? null : _pickMedicalRequest,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('Seleccionar solicitud PDF'),
            )
          else
            TextButton.icon(
              onPressed: _busy ? null : _pickMedicalRequest,
              icon: const Icon(Icons.swap_horiz),
              label: const Text('Cambiar PDF'),
            ),
          const SizedBox(height: 10),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Vincular a una orden existente'),
            value: _attachToExistingOrder,
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    _attachToExistingOrder = value;
                    _requestIdentityChecked = false;
                    _requestHumanChecked = false;
                    if (value) _pendingRequestId = null;
                  }),
          ),
          if (!_attachToExistingOrder)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ColoresVitalia.azulSuave,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text('Retomar una derivación',
                      style: Theme.of(context).textTheme.titleMedium),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (_pendingRequests.isNotEmpty)
                        SilRecordPicker(
                          label: 'Buscar derivación pendiente',
                          searchLabel: 'Buscar por archivo o correo del paciente',
                          selectedId: _pendingRequestId,
                          options: [
                            for (final pending in _pendingRequests)
                              (
                                id: pending['id'] as String,
                                title: pending['fileName'] as String,
                                detail: pending['patientEmail'] as String? ??
                                    'Paciente por identificar',
                              ),
                          ],
                          onSelected: _busy ? null : _selectPendingRequest,
                        )
                      else
                        const Text('No hay derivaciones pendientes.'),
                      IconButton.outlined(
                        onPressed: _busy ? null
                            : () => _execute(_loadPendingRequests, showNotice: false),
                        icon: const Icon(Icons.refresh_outlined),
                        tooltip: 'Actualizar derivaciones pendientes',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_medicalRequestFile != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () =>
                            _execute(_previewMedicalRequest, showNotice: false),
                  icon: _readingRequestPdf
                      ? const SizedBox(width: 18, height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.document_scanner_outlined),
                  label: Text(_readingRequestPdf
                      ? 'Leyendo documento…'
                      : _requestPreviewNotice == null || _requestPreview == null
                          ? 'Extraer datos del PDF'
                          : 'Volver a extraer datos'),
                ),
                if (!_attachToExistingOrder && _pendingRequestId == null)
                  FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _execute(_savePendingRequest, showNotice: false),
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Guardar derivación pendiente'),
                  ),
              ],
            ),
          ],
          if (!_attachToExistingOrder) ...[
            if (_pendingRequestId != null) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy
                    ? null
                    : () =>
                          _execute(_downloadPendingRequest, showNotice: false),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Descargar derivación pendiente original'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _requestPendingClosure,
                icon: const Icon(Icons.block_outlined),
                label: const Text('Cerrar derivación pendiente'),
              ),
              const SizedBox(height: 6),
              const Text(
                'El archivo está guardado en Vitalia. '
                'Puede retomar su recepción aunque cierre la sesión.',
              ),
            ],
          ],
          const SizedBox(height: 12),
          if (_readingRequestPdf)
            Semantics(liveRegion: true, child: const Text(
              'Extrayendo texto y buscando datos del paciente y exámenes…',
            ))
          else if (_requestPreviewNotice != null)
            _requestExtractionSummary(),
          if (_requestIdentitySuggestions.values.any(
            (v) => v is String && v.isNotEmpty,
          ))
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Datos identificatorios sugeridos por el PDF'),
              subtitle: const Text(
                'Coteja estas sugerencias con el documento.',
              ),
              children: [
                for (final field in <(String, String)>[
                  ('fullName', 'Nombre completo'),
                  ('identifier', 'RUT/RUN'),
                  ('birthDate', 'Fecha de nacimiento'),
                  ('email', 'Correo'),
                  ('phone', 'Teléfono'),
                  ('sex', 'Sexo'),
                ])
                  if (_requestIdentitySuggestions[field.$1]
                      case final String value)
                    ListTile(
                      dense: true,
                      title: Text(field.$2),
                      subtitle: SelectableText(value),
                    ),
              ],
            ),
        ],
      ),
      if (_hasRequestDocument) ...[
        const SizedBox(height: 12),
        _section(
          '2. Identificar al paciente',
          'Comprueba a quién pertenece la solicitud.',
          Icons.badge_outlined,
          [
            if (_attachToExistingOrder)
              DropdownButtonFormField<String>(
                initialValue: _requestOrderId,
                isExpanded: true,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Orden del paciente',
                ),
                items: [
                  for (final order in _workflowOrders.where(
                    (v) => v['status'] == 'registered',
                  ))
                    DropdownMenuItem<String>(
                      value: order['id'] as String,
                      child: Text(
                        _orderLabel(order),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _requestOrderId = value;
                        _requestIdentityChecked = false;
                        _requestHumanChecked = false;
                      }),
              )
            else ...[
              _field(
                _requestInviteEmail,
                'Correo del paciente',
                onChanged: (_) => setState(() {
                  _requestPatient.clear();
                  _requestIdentityEvidence.clear();
                  _requestPatientVerified = false;
                  _requestPatientStatus = null;
                  _requestIdentityChecked = false;
                  _requestHumanChecked = false;
                }),
              ),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _execute(_findRequestPatient, showNotice: false),
                icon: const Icon(Icons.person_search_outlined),
                label: const Text('Buscar paciente activado'),
              ),
              if (!_hasRequestPatient)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Invitar a un paciente nuevo'),
                  leading: const Icon(Icons.person_add_alt_1_outlined),
                  children: [
                    _identityMethod(_useRequestAdmissionRecord, (value) => setState(() {
                      _useRequestAdmissionRecord = value;
                      _requestPatientVerified = false; _requestIdentityEvidence.clear();
                    })),
                    const SizedBox(height: 8),
                    if (_useRequestAdmissionRecord)
                      _field(_requestIdentityEvidence, 'Folio del registro interno',
                        onChanged: (_) => setState(() => _requestPatientVerified = false))
                    else
                      const Text('Vitalia genera el folio al confirmar la verificación presencial.'),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text(
                        'Verifiqué la identidad antes de invitar',
                      ),
                      subtitle: const Text(
                        'El correo por sí solo no demuestra identidad. '
                        'No ingreses datos sensibles como evidencia.',
                      ),
                      value: _requestPatientVerified,
                      onChanged: _busy
                          ? null
                          : (value) => setState(
                              () => _requestPatientVerified = value ?? false,
                            ),
                    ),
                    OutlinedButton.icon(
                      // La invitación debe estar disponible tanto para un PDF local
                      // como para una derivación pendiente recuperada de PostgreSQL.
                      onPressed:
                          _busy ||
                              (_medicalRequestFile == null &&
                                  _pendingRequestId == null) ||
                              !_requestPatientVerified ||
                              (_useRequestAdmissionRecord &&
                                (_requestIdentityEvidence.text.trim().length < 6 ||
                                 _requestIdentityEvidence.text.trim().length > 150)) ||
                              !_validAdmissionEmail(_requestInviteEmail.text.trim())
                          ? null
                          : () => _execute(
                              () => _invitePatient(fromRequest: true),
                              showNotice: false,
                            ),
                      icon: const Icon(Icons.mark_email_read_outlined),
                      label: const Text('Emitir invitación de paciente'),
                    ),
                  ],
                ),
              if (_hasRequestPatient)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _openAdmissionProfile(
                    {'id': _requestPatient.text},
                    referral: Map<String, dynamic>.from(_requestIdentitySuggestions),
                  ),
                  icon: const Icon(Icons.badge_outlined),
                  label: const Text('Completar ficha del paciente'),
                ),
              if (_requestPatientStatus != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    _requestPatientStatus!,
                    style: const TextStyle(color: ColoresVitalia.azul),
                  ),
                ),
            ],
          ],
        ),
      ],
      if (_hasRequestDocument && _hasRequestPatient) ...[
        const SizedBox(height: 12),
        SilWorkspaceColumns(
          primary: _section(
            '3. Revisar la solicitud y los exámenes',
            'Coteja y ajusta los datos y las prestaciones antes de registrar.',
            Icons.playlist_add_check_outlined,
            [
              if (!_attachToExistingOrder) ...[
                const Text('Prestaciones solicitadas'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (code, label) in _catalog)
                      FilterChip(
                        label: Text(label),
                        selected: _requestExams.contains(code),
                        onSelected: _busy
                            ? null
                            : (selected) => setState(() {
                                if (selected) {
                                  _requestExams.add(code);
                                } else {
                                  _requestExams.remove(code);
                                }
                              }),
                      ),
                  ],
                ),
              ],
              const Text(
                'Identificador administrativo: Vitalia lo asigna automáticamente al registrar la solicitud.',
              ),
              const SizedBox(height: 8),
              _field(_requestPrescriber, 'Profesional solicitante'),
              _field(_requestDate, 'Fecha de solicitud médica (AAAA-MM-DD)'),
              const Text(
                'Fecha sugerida desde el PDF o, si falta, la de hoy. Coteja siempre con la orden médica.',
                style: TextStyle(
                  fontSize: 12,
                  color: ColoresVitalia.textoSecundario,
                ),
              ),
            ],
          ),
          secondary: _section(
            '4. Confirmar y crear la orden',
            'Confirma el cotejo para guardar la solicitud en una orden.',
            Icons.fact_check_outlined,
            [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Identidad del paciente contrastada'),
                subtitle: const Text(
                  'Comprueba que la solicitud corresponde al paciente vinculado.',
                ),
                value: _requestIdentityChecked,
                onChanged: _busy
                    ? null
                    : (v) =>
                          setState(() => _requestIdentityChecked = v ?? false),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Revisé el contenido del PDF original'),
                value: _requestHumanChecked,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _requestHumanChecked = v ?? false),
              ),
              if (_attachToExistingOrder)
                FilledButton.icon(
                  onPressed:
                      _busy || !_requestIdentityChecked || !_requestHumanChecked
                      ? null
                      : () =>
                            _execute(_attachMedicalRequest, showNotice: false),
                  icon: const Icon(Icons.post_add_outlined),
                  label: const Text('Registrar solicitud'),
                )
              else ...[
                if (_pendingRequestId == null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text('Antes de crear la orden, guarda la derivación pendiente en el paso 1. Luego confirma nuevamente el cotejo.'),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed:
                        _busy ||
                            _pendingRequestId == null ||
                            _requestPatient.text.isEmpty ||
                            _requestExams.isEmpty ||
                            !_requestIdentityChecked ||
                            !_requestHumanChecked
                        ? null
                        : () => _execute(
                            _completePendingRequest,
                            showNotice: false,
                          ),
                    icon: const Icon(Icons.post_add_outlined),
                    label: const Text('Crear orden con solicitud'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    ],
  );

  Widget _reportUpload() => _section(
    'Cargar informe para revisión',
    'Solo se reciben PDF ya validados externamente. '
        'El informe queda pendiente de revisión antes de publicarlo.',
    Icons.upload_file_outlined,
    [
      _field(
        _uploadOrderSearch,
        'Buscar orden por folio, nombre o correo',
        identifier: 'sil-upload-order-search',
        onSearch: () => _execute(
          () => _searchUploadOrders(offset: 0, search: _uploadOrderSearch.text.trim()),
          showNotice: false,
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _execute(
              () => _searchUploadOrders(offset: 0, search: _uploadOrderSearch.text.trim()),
              showNotice: false,
            ),
            icon: const Icon(Icons.search),
            label: const Text('Buscar órdenes disponibles'),
          ),
          if (_operatorSites.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 230),
              child: _siteFilter(_uploadSite, (value) {
                setState(() {
                  _uploadSite = value;
                  _uploadOrderResults = [];
                  _uploadSearchLoaded = true;
                  _uploadOffset = 0;
                  _uploadHasMore = false;
                  _selectUploadOrder(null);
                });
                _execute(() => _searchUploadOrders(offset: 0,
                    search: _uploadOrderSearch.text.trim()), showNotice: false);
              }, label: 'Sede de la orden'),
            ),
          if (_uploadSearchLoaded)
            TextButton(
              onPressed: _busy ? null : () {
                _uploadOrderSearch.clear();
                _execute(() => _searchUploadOrders(search: '', offset: 0), showNotice: false);
              },
              child: const Text('Limpiar búsqueda'),
            ),
          if (_uploadSearchLoaded && (_uploadOffset > 0 || _uploadHasMore)) ...[
            OutlinedButton(
              onPressed: _busy || _uploadOffset == 0 ? null : () => _execute(
                () => _searchUploadOrders(offset: _uploadOffset - 30),
                showNotice: false,
              ),
              child: const Text('Anteriores'),
            ),
            OutlinedButton(
              onPressed: _busy || !_uploadHasMore ? null : () => _execute(
                () => _searchUploadOrders(offset: _uploadOffset + 30),
                showNotice: false,
              ),
              child: const Text('Siguientes'),
            ),
          ],
        ],
      ),
      const SizedBox(height: 10),
      Semantics(
        liveRegion: true,
        child: Text(_uploadSearchLoaded
            ? '${_uploadOrderResults.length} ${_uploadOrderResults.length == 1 ? 'orden disponible' : 'órdenes disponibles'} en esta página'
            : 'Mostrando órdenes recientes. Usa Buscar órdenes disponibles para consultar el historial completo.'),
      ),
      const SizedBox(height: 8),
      Semantics(
        identifier: 'sil-upload-order',
        child: DropdownButtonFormField<String>(
          key: ValueKey('upload-${_labId}-${_uploadSearchTerm}-${_uploadOffset}-${_uploadOrderId}'),
          initialValue: _uploadOrderId,
          isExpanded: true,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: 'Seleccionar orden registrada',
            helperText: 'El informe se vinculará a la orden seleccionada.',
          ),
          items: [
            for (final order in _uploadChoices)
              DropdownMenuItem<String>(
                value: order['id'] as String,
                child: Text(
                  [_orderLabel(order), order['patientName'], order['siteName']]
                      .whereType<String>().where((value) => value.isNotEmpty).join(' · '),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: _busy
              ? null
              : (v) => setState(() => _selectUploadOrder(v)),
        ),
      ),
      if (_uploadSearchLoaded && _uploadOrderResults.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text('No se encontraron órdenes registradas. Revisa el folio o busca por nombre.'),
        ),
      if (_uploadOrderId != null) ...[
        const SizedBox(height: 10),
        for (final order in _uploadChoices.where((row) => row['id'] == _uploadOrderId))
          Card(
            child: ListTile(
              leading: const Icon(Icons.assignment_turned_in_outlined),
              title: Text('Orden seleccionada: ${_folio(order)}'),
              subtitle: Text([order['patientName'] ?? 'Paciente no informado',
                order['siteName']].whereType<String>().join(' · ')),
            ),
          ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickPdf,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: Text(_pdf?.name ?? 'Elegir archivo PDF (máx. 2 MiB)'),
        ),
      ],
      if (_uploadOrderId != null && _pdf != null) ...[
        const SizedBox(height: 8),
        _field(
          _reportProfessional,
          'Profesional que autorizó el PDF',
          identifier: 'sil-report-professional',
        ),
        _field(
          _reportReference,
          'Referencia de autorización externa',
          identifier: 'sil-report-reference',
        ),
        _field(_reportDate, 'Fecha de autorización (AAAA-MM-DD)'),
        OutlinedButton.icon(
          onPressed: _busy ? null : _selectReportDate,
          icon: const Icon(Icons.calendar_today_outlined),
          label: const Text('Elegir fecha de autorización'),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text('El informe ya fue autorizado fuera de Vitalia'),
          value: _externallyAuthorized,
          onChanged: _busy
              ? null
              : (v) => setState(() => _externallyAuthorized = v ?? false),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: const Text(
            'Confirmé que el PDF corresponde al paciente de la orden',
          ),
          value: _confirmedMatch,
          onChanged: _busy
              ? null
              : (v) => setState(() => _confirmedMatch = v ?? false),
        ),
        FilledButton.icon(
          onPressed: _busy || !_externallyAuthorized || !_confirmedMatch
              ? null
              : () => _execute(_attachReport, showNotice: false),
          icon: const Icon(Icons.upload_file_outlined),
          label: const Text('Adjuntar para revisión'),
        ),
      ],
    ],
  );

  void _setReviewSelection(Map<String, dynamic>? order) {
    _reviewOrderId = order?['id'] as String?;
    _reviewSelectedOrder = order;
    _reviewPdfDownloaded = false;
    _reviewConfirmed = false;
  }

  void _continueReview(Map<String, dynamic> order) {
    setState(() {
      if (_reviewOrderId != order['id']) _setReviewSelection(order);
      _error = null;
      _notice = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final detail = _reviewDetailKey.currentContext;
      if (detail != null) {
        _reviewDownloadFocus.requestFocus();
        Scrollable.ensureVisible(detail, alignment: 0.1);
      }
    });
  }

  Widget _reviewPanel() {
    final selected = _reviewSelectedOrder;
    final queue = _section(
      'Informes pendientes',
      '',
      Icons.inbox_outlined,
      [
        _field(_reviewSearchInput, 'Folio, nombre o correo del paciente',
          onSearch: _searchReviewQueue),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              onPressed: _busy ? null : _searchReviewQueue,
              icon: const Icon(Icons.search),
              label: const Text('Buscar informes'),
            ),
            if (_operatorSites.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 215),
                child: _siteFilter(_reviewSite, (value) {
                  setState(() => _reviewSite = value);
                  _searchReviewQueue();
                }),
              ),
            if (_reviewSearch.isNotEmpty || _reviewSite.isNotEmpty)
              TextButton(
                onPressed: _busy ? null : () {
                  _reviewSearchInput.clear();
                  setState(() => _reviewSite = '');
                  _searchReviewQueue();
                },
                child: const Text('Limpiar filtros'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (!_busy)
          Semantics(
            liveRegion: true,
            child: Text(_reviewOrders.isEmpty
                ? 'No hay informes para los filtros seleccionados.'
                : '${_reviewOrders.length} informes en esta página'),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_reviewOffset > 0)
              OutlinedButton(
                onPressed: _busy ? null : () => _execute(
                  () => _changeReviewPage(_reviewOffset - _reviewPageSize), showNotice: false),
                child: const Text('Revisiones anteriores'),
              ),
            if (_reviewOffset > 0 || _moreReviewOrders)
              Text('Página ${_reviewOffset ~/ _reviewPageSize + 1}'),
            if (_moreReviewOrders && _reviewOffset < 10000)
              OutlinedButton(
                onPressed: _busy ? null : () => _execute(
                  () => _changeReviewPage(_reviewOffset + _reviewPageSize), showNotice: false),
                child: const Text('Revisiones siguientes'),
              ),
            IconButton.outlined(
              onPressed: _busy ? null : () => _execute(
                () => _loadReviewPage(offset: _reviewOffset), showNotice: false),
              icon: const Icon(Icons.refresh_outlined),
              tooltip: 'Actualizar revisiones',
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (final order in _reviewOrders)
          SilWorkbenchRow(
            key: ValueKey('sil-review-order-${order['id']}'),
            icon: Icons.description_outlined,
            selected: _reviewOrderId == order['id'],
            primary: Text(_folio(order), style: const TextStyle(fontWeight: FontWeight.w800)),
            secondary: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (order['patientName'] case final String name) Text(name),
                if (order['siteName'] case final String site) Text(site),
              ],
            ),
            action: Semantics(
              identifier: 'sil-review-order-${order['id']}',
              selected: _reviewOrderId == order['id'],
              child: FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _continueReview(order),
                icon: Icon(_reviewOrderId == order['id'] ? Icons.check_circle_outline : Icons.open_in_new),
                label: Text(_reviewOrderId == order['id']
                    ? 'Revisión abierta' : 'Abrir revisión'),
              ),
            ),
          ),
      ],
    );
    final detail = _section(
      selected == null ? 'Revisión y publicación' : 'Revisando ${_folio(selected)}',
      selected == null
          ? 'Selecciona un informe de la bandeja para revisar el PDF y su autorización.'
          : [_folio(selected), selected['patientName'], selected['siteName']]
              .whereType<String>().join(' · '),
      Icons.fact_check_outlined,
      [
        if (_reviewOrderId != null) ...[
          DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Icon(Icons.fact_check_outlined,
                    color: Theme.of(context).colorScheme.onPrimaryContainer),
                const SizedBox(width: 10),
                Expanded(child: Text(
                  'Revisión abierta · ${selected == null ? 'Informe seleccionado' : _folio(selected)}',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                )),
              ]),
            ),
          ),
          const SizedBox(height: 10),
          if (_error case final String error)
            Semantics(liveRegion: true, child: Text(error,
              style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const Text('Descarga el PDF original, coteja la autorización externa y confirma antes de publicar.'),
          const SizedBox(height: 8),
          SilWorkspaceStatus(
            label: _reviewPdfDownloaded
                ? 'Paso 1 completado · PDF preparado'
                : 'Paso 1 pendiente · Descargar PDF',
            positive: _reviewPdfDownloaded),
          const SizedBox(height: 8),
          FilledButton.icon(
            focusNode: _reviewDownloadFocus,
            onPressed: _busy
                ? null
                : () => _execute(_downloadReportForReview, showNotice: false),
            icon: const Icon(Icons.picture_as_pdf_outlined),
            label: const Text('Descargar PDF para revisión'),
          ),
        ],
        if (_reviewOrderId != null && _reviewPdfDownloaded) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: SilWorkspaceStatus(
              label: _reviewConfirmed
                  ? 'Paso 2 completado · Autorización cotejada'
                  : 'Paso 2 pendiente · Cotejar autorización externa',
              positive: _reviewConfirmed),
          ),
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text(
              'Confirmo que revisé el PDF y su autorización externa',
            ),
            value: _reviewConfirmed,
            onChanged: _busy || !_reviewPdfDownloaded
                ? null
                : (v) => setState(() => _reviewConfirmed = v ?? false),
          ),
          FilledButton.icon(
            onPressed: _busy || !_reviewConfirmed
                ? null
                : () => _execute(() async { await _publishReport(); }, showNotice: false),
            icon: const Icon(Icons.verified_outlined),
            label: const Text('Publicar informe'),
          ),
        ],
      ],
    );
    return SilWorkspaceColumns(
      primaryFlex: 7,
      secondaryFlex: 5,
      primary: queue,
      secondary: KeyedSubtree(key: _reviewDetailKey, child: detail),
    );
  }

  void _searchReviewQueue() {
    _execute(() async {
      setState(() {
        _reviewSearch = _reviewSearchInput.text.trim();
        _setReviewSelection(null);
      });
      await _loadReviewPage(offset: 0);
    }, showNotice: false);
  }

  Future<void> _loadPatients({required int offset, String? search}) async {
    final lab = _labId;
    if (lab == null) return;
    final term = search ?? _activePatientSearch;
    final query = Uri(queryParameters: {
      'limit': '$_patientPageSize', 'offset': '$offset', if (term.isNotEmpty) 'search': term,
    }).query;
    final data = await widget.api.silMainRequest('/labs/$lab/patients?$query');
    if (!mounted || _labId != lab) return;
    setState(() {
      _patients = (data['patients'] as List? ?? [])
          .map((entry) => Map<String,dynamic>.from(entry as Map)).toList();
      _patientOffset = offset;
      _activePatientSearch = term;
      _morePatients = data['hasMore'] == true;
      _preadmissionEnabled = data['preadmissionEnabled'] == true;
    });
  }

  void _openSection(_StationSection section, {String? orderStatus}) {
    if (_busy || section == _activeSection) return;
    setState(() {
      _activeSection = section;
      if (orderStatus != null) {
        _orderSearch.clear();
        _activeOrderSearch = '';
        _orderSite = '';
        _ordersPatient = null;
        _orderPage = [];
      }
    });
    if (section == _StationSection.patients) {
      _execute(() => _loadPatients(offset: 0), showNotice: false);
    } else if (section == _StationSection.orders) {
      _execute(() async {
        await _loadOrderPage(
          offset: orderStatus == null ? _orderOffset : 0,
          status: orderStatus,
        );
      }, showNotice: false);
    } else if (section == _StationSection.review && _canReview) {
      _execute(() => _loadReviewPage(offset: 0), showNotice: false);
    }
  }

  String _patientName(Map<String,dynamic> patient) {
    final name = [patient['givenNames'], patient['familyNames']].whereType<String>().join(' ').trim();
    return name.isEmpty ? patient['email'] as String : name;
  }

  Future<void> _searchPatients() =>
      _loadPatients(offset: 0, search: _patientSearch.text.trim());

  Widget _patientDirectory() => _section(
    'Directorio de pacientes', '',
    Icons.badge_outlined, [
      _field(_patientSearch, 'Buscar por nombre, correo o RUT verificado',
        onSearch: () => _execute(_searchPatients, showNotice: false)),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonalIcon(
            onPressed: _busy ? null : () => _execute(_searchPatients, showNotice: false),
            icon: const Icon(Icons.search),
            label: const Text('Buscar pacientes'),
          ),
          if (_activePatientSearch.isNotEmpty)
            TextButton(
              onPressed: _busy ? null : () {
                _patientSearch.clear();
                _execute(_searchPatients, showNotice: false);
              },
              child: const Text('Limpiar búsqueda'),
            ),
        ],
      ),
      if (!_busy)
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('Página ${_patientOffset ~/ _patientPageSize + 1} · ${_patients.length} pacientes en esta página'),
          ),
        ),
      if (_patientOffset > 0 || _morePatients)
        Wrap(spacing: 8, children: [
          OutlinedButton(
            onPressed: _busy || _patientOffset == 0 ? null :
              () => _execute(() => _loadPatients(offset: _patientOffset - _patientPageSize), showNotice: false),
            child: const Text('Anterior'),
          ),
          OutlinedButton(
            onPressed: _busy || !_morePatients || _patientOffset >= 10000 ? null :
              () => _execute(() => _loadPatients(offset: _patientOffset + _patientPageSize), showNotice: false),
            child: const Text('Siguiente'),
          ),
        ]),
      if (_patients.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: OperatorNextStep(
            icon: Icons.person_search_outlined,
            title: 'Sin pacientes en esta búsqueda',
            message: 'Prueba otro nombre, correo o RUT verificado. Si el paciente aún no tiene acceso, usa «Invitar paciente».',
          ),
        ),
      for (final patient in _patients)
        SilWorkbenchRow(
          icon: Icons.person_outline,
          primary: Text(_patientName(patient),
            style: const TextStyle(fontWeight: FontWeight.w700)),
          secondary: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_patientName(patient) != patient['email']) Text(patient['email'] as String),
              if (patient['identityStatus'] case final String status)
                Text(switch (status) {
                  'verified' => 'RUT verificado',
                  'declared' => 'Ficha declarada por la cuenta',
                  _ => 'Ficha de identidad sin completar',
                }),
            ],
          ),
          action: PopupMenuButton<String>(
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'profile', child: Text('Revisar ficha e identidad')),
              PopupMenuItem(value: 'patients', child: Text('Ver órdenes del paciente')),
              PopupMenuItem(value: 'requests', child: Text('Recibir solicitud')),
              PopupMenuItem(value: 'orders', child: Text('Crear orden manual')),
            ],
            child: const SizedBox(
              height: 48,
              child: Center(widthFactor: 1.3, child: Text('Acciones')),
            ),
            tooltip: 'Acciones del paciente: ${_patientName(patient)} (${patient['email']})',
            enabled: !_busy,
            onSelected: (action) {
              if (action == 'profile') {
                _openAdmissionProfile(patient);
                return;
              }
              final section = _StationSection.values.byName(action);
              if (section == _StationSection.patients) {
                _showPatientOrders(patient);
                return;
              }
              if (section == _StationSection.requests) {
                _requestPatient.text = patient['id'] as String;
                _requestInviteEmail.text = patient['email'] as String;
                _attachToExistingOrder = false;
                _requestIdentityChecked = false;
                _requestHumanChecked = false;
              } else {
                _manualPatient = patient;
              }
              _openSection(section);
            },
          ),
        ),
    ],
  );

  Future<void> _openAdmissionProfile(Map<String,dynamic> patient, {
    Map<String,dynamic>? referral,
  }) async {
    final lab = _labId;
    final id = patient['id'];
    if (lab == null || id is! String || _busy) return;
    final path = '/labs/$lab/patients/$id/profile';
    await _execute(() async {
      final data = await widget.api.silMainRequest(path);
      if (!mounted || _labId != lab) return;
      final saved = await showDialog<bool>(
        context: context, barrierDismissible: false,
        builder: (_) => _AdmissionProfileDialog(
          api: widget.api, path: path, initial: data,
          referral: referral,
          onExpired: widget.onExpired,
        ),
      );
      if (saved == true && mounted && _labId == lab) {
        await _loadPatients(offset: _patientOffset);
        if (mounted && _labId == lab) {
          setState(() => _notice = 'Ficha actualizada y cotejo registrado en auditoría.');
        }
      }
    }, showNotice: false);
  }

  List<SilWorkspaceTab> _operatorTabs() {
    final pending = _summaryCount(
      'inReview',_orders.where(_isReviewable).length);
    final destinations = [
      (_StationSection.dashboard, Icons.dashboard_outlined, 'Resumen'),
      (_StationSection.orders, Icons.assignment_outlined, 'Órdenes'),
      (_StationSection.requests, Icons.note_add_outlined, 'Recibir solicitud'),
      (_StationSection.patients, Icons.badge_outlined, 'Pacientes'),
      (_StationSection.clinical, Icons.science_outlined, 'Muestras y resultados'),
      if (_canReview)
        (_StationSection.review, Icons.fact_check_outlined, 'Revisión interna ($pending)'),
    ];
    return [
        for (final (section, icon, label) in destinations)
          SilWorkspaceTab(
            label: label, icon: icon,
            selected: _activeSection == section,
            onPressed: _busy ? null : () => _openSection(section),
          ),
    ];
  }

  List<SilWorkspaceTab> _adminTabs() => [
      SilWorkspaceTab(
        label: 'Laboratorios', icon: Icons.business_outlined,
        selected: _adminSection == _AdminSection.laboratories,
        onPressed: _busy ? null : () => setState(
          () => _adminSection = _AdminSection.laboratories),
      ),
      SilWorkspaceTab(
        label: 'Sedes', icon: Icons.location_on_outlined,
        selected: _adminSection == _AdminSection.sites,
        onPressed: _busy ? null : () => setState(() => _adminSection = _AdminSection.sites),
      ),
      SilWorkspaceTab(
        label: 'Operadores y permisos', icon: Icons.admin_panel_settings_outlined,
        selected: _adminSection == _AdminSection.operators,
        onPressed: _busy ? null : () => setState(
          () => _adminSection = _AdminSection.operators),
      ),
      SilWorkspaceTab(
        label: 'Actividad', icon: Icons.history_outlined,
        selected: _adminSection == _AdminSection.activity,
        onPressed: _busy ? null : () => setState(
          () => _adminSection = _AdminSection.activity),
      ),
  ];

  Widget _adminActivity() {
    final active = _labStaff.where((member) => member['active'] == true).length;
    final allowed = _labStaff.where((member) =>
        member['active'] == true && member['canReviewReports'] == true).length;
    final overview = SilWorkspaceSurface(
      padding: const EdgeInsets.all(20),
      child: SilAdministrationOverview(
        api: widget.api,
        onExpired: widget.onExpired,
      ),
    );
    final audit = SilWorkspaceSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: ColoresVitalia.azulSuave,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Icon(Icons.manage_history_outlined,
                    color: ColoresVitalia.azul, size: 24),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Auditoría administrativa',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(
            'Consulta los cambios de personal, invitaciones y sedes '
            'con el registro de quién realizó cada acción.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: ColoresVitalia.textoSecundario,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _showAdminHistory(invitations: false),
            icon: const Icon(Icons.history),
            label: const Text('Ver auditoría administrativa'),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(
          section: true,
          title: 'Estado administrativo',
          description: 'Resumen actualizado del personal y los permisos del laboratorio.',
          actions: [
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => _execute(_loadStaff, showNotice: false),
              icon: const Icon(Icons.refresh),
              label: const Text('Actualizar estado administrativo'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SilAdminMetrics(metrics: [
          SilAdminMetric(label: 'Operadores asociados',
            value: _staffLoaded ? _labStaff.length.toString() : '—',
            icon: Icons.people_outline, detail: 'Personal vinculado'),
          SilAdminMetric(label: 'Operadores activos',
            value: _staffLoaded ? active.toString() : '—',
            icon: Icons.check_circle_outline, detail: 'Con acceso habilitado'),
          SilAdminMetric(label: 'Permisos de revisión',
            value: _staffLoaded ? allowed.toString() : '—',
            icon: Icons.fact_check_outlined, detail: 'Operadores autorizados'),
        ]),
        const SizedBox(height: 18),
        LayoutBuilder(builder: (context, dimensions) {
          if (dimensions.maxWidth < 920) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                overview,
                const SizedBox(height: 14),
                audit,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 7, child: overview),
              const SizedBox(width: 18),
              Expanded(flex: 4, child: audit),
            ],
          );
        }),
      ],
    );
  }

  Widget _adminContent() => switch (_adminSection) {
    _AdminSection.laboratories => _laboratoryDirectory(),
    _AdminSection.sites => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SilWorkspaceHeading(title: 'Sedes', actions: [_labSelector()]),
        if (_labId case final String labId) ...[
          const SizedBox(height: 16),
          SilAdminSites(
            key: ValueKey(labId),
            api: widget.api,
            labId: labId,
            labName: _labs.firstWhere((lab) => lab['id'] == labId)['displayName'] as String,
            onExpired: widget.onExpired,
          ),
        ],
      ],
    ),
    _AdminSection.operators =>
      _labId == null
          ? const SilWorkspaceHeading(
              section: true,
              title: 'Selecciona un laboratorio',
              description:
                  'Registra un laboratorio para gestionar su personal.',
            )
          : _staffDirectory(),
    _AdminSection.activity =>
      _labId == null
          ? const SilWorkspaceHeading(
              section: true,
              title: 'Selecciona un laboratorio',
              description: 'El estado administrativo corresponde al laboratorio seleccionado.',
            )
          : _adminActivity(),
  };

  Widget _dashboard() {
    final isTotal = _operatorSummary != null;
    final tasks = [
      (
        Icons.note_add_outlined,
        'Derivaciones pendientes',
        _summaryCount('pendingRequests', _pendingRequests.length),
        _StationSection.requests,
      ),
      (
        Icons.inventory_2_outlined,
        'Órdenes registradas',
        _summaryCount(
          'registered',
          _orders.where((o) => o['status'] == 'registered').length,
        ),
        _StationSection.orders,
      ),
      if (_canReview)
        (
          Icons.fact_check_outlined,
          'Informes por revisar',
          _summaryCount('inReview', _orders.where(_isReviewable).length),
          _StationSection.review,
        ),
    ];
    final totals = [
      ('Total de órdenes', _summaryCount('ordersTotal', _orders.length)),
      (
        'Informes publicados',
        _summaryCount(
          'published',
          _orders.where((o) => o['status'] == 'report_published').length,
        ),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _labSelector(),
              IconButton.outlined(
                onPressed: _busy
                    ? null
                    : () => _execute(_loadLabs, showNotice: false),
                tooltip: 'Actualizar estación',
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        SilOperatorDeskBanner(
          action: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD8EDCA),
              foregroundColor: const Color(0xFF18382C),
            ),
            onPressed: _busy ? null : () => _openSection(_StationSection.requests),
            icon: const Icon(Icons.note_add_outlined),
            label: const Text('Recibir solicitud de exámenes'),
          ),
        ),
        const SizedBox(height: 28),
        SilWorkspaceHeading(
          section: true,
          key: ValueKey(isTotal ? 'sil-summary-full' : 'sil-summary-recent'),
          title: 'Tareas del laboratorio',
          description: isTotal
              ? 'Tareas y órdenes visibles según tus permisos de sede.'
              : 'Cifras parciales de los registros recientes cargados.',
        ),
        const SizedBox(height: 14),
        LayoutBuilder(builder: (context, constraints) {
          const gap = 16.0;
          final columns = constraints.maxWidth >= tasks.length * 218
              ? tasks.length
              : constraints.maxWidth >= 500 ? 2 : 1;
          final tileWidth = (constraints.maxWidth - gap * (columns - 1)) / columns;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final (icon, title, count, section) in tasks)
                SizedBox(
                  width: tileWidth,
                  child: SilWorkspaceSurface(
                    child: InkWell(
                      onTap: _busy
                          ? null
                          : () => _openSection(
                              section,
                              orderStatus: section == _StationSection.orders
                                  ? 'registered' : null,
                            ),
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Icon(
                                  icon,
                                  color: section == _StationSection.review && count > 0
                                      ? const Color(0xFF824C00)
                                      : ColoresVitalia.azul,
                                ),
                                const Icon(Icons.arrow_forward, size: 18),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '$count',
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                            Text(
                              title,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        }),
        const SizedBox(height: 24),
        SilWorkspaceColumns(
          primaryFlex: 7,
          secondaryFlex: 4,
          primary: _ordersPanel(recent: true),
          secondary: _section(
            'Acciones del laboratorio',
            '',
            Icons.bolt_outlined,
            [
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openSection(_StationSection.orders),
                icon: const Icon(Icons.assignment_outlined),
                label: const Text('Consultar todas las órdenes'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _openSection(_StationSection.patients),
                icon: const Icon(Icons.badge_outlined),
                label: const Text('Buscar un paciente'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 24,
          runSpacing: 10,
          children: [
            for (final (title, count) in totals)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: Text(title)),
                  const SizedBox(width: 8),
                  Text('$count'),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _operatorSubpage({
    required String title,
    String? description,
    required Widget child,
    Widget? support,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DecoratedBox(
        decoration: const BoxDecoration(
          color: ColoresVitalia.blanco,
          borderRadius: BorderRadius.all(Radius.circular(18)),
          border: Border.fromBorderSide(BorderSide(color: ColoresVitalia.borde)),
          boxShadow: [BoxShadow(color: Color(0x15102C28), blurRadius: 16, offset: Offset(0, 5))],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: SilWorkspaceHeading(
            title: title,
            description: description,
            actions: [_labSelector()],
          ),
        ),
      ),
      const SizedBox(height: 18),
      if (support != null) ...[
        support,
        const SizedBox(height: 14),
      ],
      child,
    ],
  );

  Widget _station() {
    if (_labId == null) return const SizedBox.shrink();
    return switch (_activeSection) {
      _StationSection.dashboard => _dashboard(),
      _StationSection.orders => _operatorSubpage(
        title: 'Órdenes',
        support: SilWorkspaceColumns(
          primary: SilWorkspaceDisclosure(
            title: 'Cargar informe para revisión',
            icon: Icons.upload_file_outlined,
            child: _reportUpload(),
          ),
          secondary: SilWorkspaceDisclosure(
            title: 'Crear orden sin derivación PDF',
            icon: Icons.post_add_outlined,
            child: _newOrder(),
          ),
        ),
        child: _ordersPanel(),
      ),
      _StationSection.requests => _operatorSubpage(
        title: 'Recibir solicitud',
        child: _requestIntake(),
      ),
      _StationSection.patients => _operatorSubpage(
        title: 'Pacientes',
        support: SilWorkspaceColumns(
          primary: SilWorkspaceDisclosure(
            title: 'Registrar acceso sin orden médica',
            icon: Icons.person_add_alt_1_outlined,
            child: _patientLink(),
          ),
          secondary: OutlinedButton.icon(
            onPressed: _busy ? null : _redeemPatientLink,
            icon: const Icon(Icons.link),
            label: const Text('Vincular cuenta existente'),
          ),
        ),
        child: _patientDirectory(),
      ),
      _StationSection.clinical => _operatorSubpage(
        title: 'Control de muestras y resultados',
        description: 'Selecciona una orden registrada para continuar con muestras y resultados.',
        support: _workflowOrders.isEmpty
            ? OperatorNextStep(
                icon: Icons.science_outlined,
                title: 'No hay órdenes disponibles',
                message: 'Primero recibe una solicitud médica y registra su orden. Después aparecerá aquí para continuar con el trabajo del laboratorio.',
                action: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _openSection(_StationSection.requests),
                  icon: const Icon(Icons.upload_file_outlined),
                  label: const Text('Recibir solicitud médica'),
                ),
              )
            : null,
        child: _section(
          'Muestras y resultados',
          'Abre una orden de la estación o busca en el directorio completo por sede y folio.',
          Icons.science_outlined, [
            TextButton.icon(
              onPressed: _busy ? null : () => _openSection(_StationSection.orders),
              icon: const Icon(Icons.manage_search_outlined),
              label: const Text('Buscar en todas las órdenes'),
            ),
            const SizedBox(height: 8),
            SilMainClinicalPanel(
              key: ValueKey(_labId),
              api: widget.api,
              labId: _labId!,
              orders: _workflowOrders.toList(),
              initialOrderId: _clinicalOrder?['id'] as String?,
              onOrderChanged: (id) => _clinicalOrder =
                _workflowOrders.firstWhere((order) => order['id'] == id),
              canReview: _canReview,
              onReportGenerated: (id) {
                final order = _workflowOrders.firstWhere((row) => row['id'] == id);
                _openReportReview(_folio(order));
              },
              onExpired: widget.onExpired,
            ),
          ],
        ),
      ),
      _StationSection.review => _canReview
          ? _operatorSubpage(
              title: 'Bandeja de revisión',
              child: _reviewPanel(),
            )
          : _dashboard(),
    };
  }

  Widget _labSelector() {
    if (_labs.isEmpty) {
      if (_busy) return const SizedBox.shrink();
      return Text(_admin
          ? 'Registra un laboratorio para comenzar.'
          : 'No tienes laboratorios asociados. Solicita acceso a administración.');
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: DropdownButtonFormField<String>(
        initialValue: _labId,
        isExpanded: true,
        decoration: const InputDecoration(
          border: OutlineInputBorder(), labelText: 'Laboratorio', isDense: true,
        ),
        items: [
          for (final lab in _labs)
            DropdownMenuItem<String>(
              value: lab['id'] as String,
              child: Text(lab['displayName'] as String, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _busy ? null : _selectLab,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) {
      final showProfileLabel = viewport.maxWidth >= 760;
      return Scaffold(
      backgroundColor: ColoresVitalia.fondoAzul,
      appBar: AppBar(
        backgroundColor: ColoresVitalia.superficie,
        surfaceTintColor: Colors.transparent,
        title: const SilWorkspaceBrand(),
        actions: [
          if (_operator)
            showProfileLabel
                ? TextButton.icon(
                    onPressed: _busy ? null : _openOperatorProfile,
                    icon: const Icon(Icons.account_circle_outlined),
                    label: const Text('Mi perfil y permisos'),
                  )
                : IconButton(
                    onPressed: _busy ? null : _openOperatorProfile,
                    tooltip: 'Mi perfil y permisos',
                    icon: const Icon(Icons.account_circle_outlined),
                  ),
          if (_admin && MediaQuery.sizeOf(context).width >= 700)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(child: SilWorkspaceRoleLabel(
                label: _admin ? 'Administrador' : 'Operador',
                icon: _admin ? Icons.admin_panel_settings_outlined :
                  Icons.medical_services_outlined,
              )),
            ),
          IconButton(
            onPressed: widget.onLogout,
            tooltip: 'Cerrar sesión',
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, _) {
          final tabs = _admin ? _adminTabs() : _operatorTabs();
          final label = _admin
              ? 'Navegación de administración'
              : 'Navegación del operador';
          final content = LayoutBuilder(builder: (context, constraints) {
                return SingleChildScrollView(
                  key: ValueKey((_activeSection, _adminSection)),
                  padding: EdgeInsets.symmetric(
                    horizontal: constraints.maxWidth < 600 ? 16 : 28,
                    vertical: constraints.maxWidth < 600 ? 20 : 26,
                  ),
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1480),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_admin && _adminSection == _AdminSection.activity) ...[
                            SilWorkspaceHeading(
                              title: 'Actividad del laboratorio',
                              description: 'Supervisa sedes, personal y operaciones administrativas.',
                              actions: [_labSelector()],
                            ),
                            const SizedBox(height: 18),
                          ],
                          if (_busy)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 18),
                              child: Semantics(
                                liveRegion: true,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    LinearProgressIndicator(
                                      semanticsLabel: 'Procesando operación en Vitalia'),
                                    SizedBox(height: 8),
                                    Text('Procesando tu acción. Los botones se habilitarán al terminar.',
                                      style: TextStyle(
                                        color: ColoresVitalia.textoSecundario,
                                        fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                            ),
                          if (_error != null || _notice != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 20),
                              child: Semantics(
                                liveRegion: true,
                                child: OperatorNextStep(
                                  icon: _error != null
                                      ? Icons.error_outline : Icons.check_circle_outline,
                                  title: _error != null ? 'Revisa la operación' : 'Operación completada',
                                  message: _error ?? _notice!,
                                  accent: _error != null
                                      ? ColoresVitalia.error : ColoresVitalia.verde,
                                  background: _error != null
                                      ? ColoresVitalia.errorSuave : ColoresVitalia.verdeSuave,
                                  action: _error == null && _noticeAction != null
                                      ? FilledButton.icon(
                                          onPressed: _busy ? null : _noticeAction!.run,
                                          icon: const Icon(Icons.arrow_forward),
                                          label: Text(_noticeAction!.label),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                          if (_operator)
                            _labId == null ? _labSelector() : _station(),
                          if (_admin) _adminContent(),
                          const SizedBox(height: 12),
                        ],
                      ),
                    ),
                  ),
                );
          });
          return Column(
            children: [
              SilWorkspaceTopNavigation(label: label, tabs: tabs),
              Expanded(child: content),
            ],
          );
        }),
      ),
    );
    },
  );
}


/// Edición supervisada de una ficha vinculada; no crea cuentas ni cambia correos.
class _AdmissionProfileDialog extends StatefulWidget {
  const _AdmissionProfileDialog({required this.api, required this.path,
    required this.initial, required this.onExpired, this.referral});
  final AuthApi api;
  final String path;
  final Map<String,dynamic> initial;
  final Map<String,dynamic>? referral;
  final VoidCallback onExpired;
  @override
  State<_AdmissionProfileDialog> createState() => _AdmissionProfileDialogState();
}
class _AdmissionProfileDialogState extends State<_AdmissionProfileDialog> {
  final _form = GlobalKey<FormState>();
  late final Map<String,TextEditingController> _fields;
  late final Map? _profile;
  late final bool _referralMismatch;
  late String _reason;
  bool _confirmed = false, _saving = false;
  String? _error;
  static const _labels = {
    'firstName':'Primer nombre','additionalNames':'Otros nombres',
    'firstSurname':'Primer apellido','secondSurname':'Segundo apellido',
    'birthDate':'Fecha de nacimiento (AAAA-MM-DD)','rut':'RUT (si corresponde)',
    'phone':'Teléfono (opcional)',
  };
  @override
  void initState() {
    super.initState();
    _profile = widget.initial['profile'] as Map?;
    _reason = _profile == null ? 'initial_admission' : 'document_review';
    _fields = {for (final key in _labels.keys)
      key: TextEditingController(text: _profile?[key] as String? ?? '')};
    final referral = widget.referral;
    final suggestedEmail = (referral?['email'] as String?)?.trim().toLowerCase();
    final accountEmail = (widget.initial['email'] as String?)?.trim().toLowerCase();
    _referralMismatch = suggestedEmail != null && suggestedEmail.isNotEmpty &&
        suggestedEmail != accountEmail;
    // Sugerencias solo para una ficha nueva. Nunca sobrescribir una existente.
    // El operador debe cotejar el documento y confirmar antes de guardar.
    if (referral != null && _profile == null && !_referralMismatch) {
      for (final (key, source) in [
        ('birthDate', 'birthDate'), ('rut', 'identifier'), ('phone', 'phone'),
      ]) {
        final value = referral[source];
        if (value is String) _fields[key]!.text = value;
      }
      final fullName = (referral['fullName'] as String?)?.trim() ?? '';
      final parts = fullName.split(RegExp(r'\s+'));
      // No adivinar la separación de nombres compuestos o apellidos.
      if (parts.length == 2) {
        _fields['firstName']!.text = parts.first;
        _fields['firstSurname']!.text = parts.last;
      }
    }
  }
  @override
  void dispose() {
    for (final controller in _fields.values) { controller.dispose(); }
    super.dispose();
  }
  bool get _identityChanged => _labels.keys.where((key) => key != 'phone').any((key) =>
    (_profile?[key] as String? ?? '') != _fields[key]!.text.trim());
  Future<void> _save() async {
    if (_saving || _referralMismatch || !_confirmed || !_form.currentState!.validate()) return;
    if (_profile?['rutVerified'] == true && _identityChanged && _reason != 'identity_rectification') {
      setState(() => _error = 'Selecciona Rectificación de identidad si modificas datos verificados.');
      return;
    }
    setState(() { _saving = true; _error = null; });
    try {
      await widget.api.silMainRequest(widget.path, body: {
        'profile': {
          'revision': _profile?['revision'],
          for (final entry in _fields.entries)
            entry.key: entry.value.text.trim().isEmpty ? null : entry.value.text.trim(),
        },
        'identityConfirmed': true, 'reason': _reason,
      });
      if (mounted) Navigator.pop(context, true);
    } on AuthFailure catch (error) {
      if (!mounted) return;
      if (error.status == 401) { Navigator.pop(context); widget.onExpired(); return; }
      setState(() => _error = error.status == 409
        ? 'No se guardó: la ficha cambió, el RUT ya está asociado o la rectificación no es válida. Revisa los datos o vuelve a abrir la ficha.'
        : error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
  @override
  Widget build(BuildContext context) {
    final history = (widget.initial['history'] as List? ?? []).whereType<Map>();
    return PopScope(canPop: !_saving, child: AlertDialog(
      scrollable: true, title: const Text('Ficha e identidad'),
      content: SizedBox(width: 540, child: Form(key: _form, child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.initial['email'] as String? ?? '', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Text(_profile?['rutVerified'] == true ? 'RUT verificado' :
            'Identidad pendiente de cotejo', style: Theme.of(context).textTheme.labelLarge),
          const Text('Coteja el documento original en presencia del paciente. No cambies la ficha para asignarla a otra persona.'),
          if (_referralMismatch)
            const Text('El correo de la derivación no coincide con la cuenta. No se copiaron sugerencias; comprueba la identidad antes de continuar.')
          else if (widget.referral?.values.any((value) => value is String && value.isNotEmpty) == true) ...[
            const SizedBox(height: 8),
            const Text('Datos sugeridos por la derivación. Confirma cada campo antes de guardar. La ficha existente no se sobrescribe.'),
            if (widget.referral?['fullName'] case final String fullName)
              SelectableText('Nombre en el PDF: $fullName'),
          ],
          const SizedBox(height: 12),
          for (final entry in _labels.entries)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: TextFormField(
              controller: _fields[entry.key], enabled: !_saving,
              maxLength: entry.key == 'rut' ? 20 : entry.key == 'birthDate' ? 10 : entry.key == 'phone' ? 40 : 150,
              decoration: InputDecoration(labelText: entry.value, counterText: ''),
              onChanged: (_) => setState(() { _confirmed = false; _error = null; }),
              validator: (value) {
                final text = value?.trim() ?? '';
                if (const {'firstName','firstSurname','birthDate'}.contains(entry.key) && text.isEmpty) return 'Completa este dato.';
                if (entry.key == 'birthDate' && !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return 'Usa AAAA-MM-DD.';
                if (entry.key == 'rut' && _profile?['rut'] != null && text.isEmpty) return 'No elimines el identificador existente.';
                return null;
              },
            )),
          DropdownButtonFormField<String>(
            initialValue: _reason, isExpanded: true, decoration: const InputDecoration(labelText: 'Motivo'),
            items: [
              if (_profile == null) const DropdownMenuItem(value: 'initial_admission', child: Text('Admisión inicial')),
              if (_profile != null) ...const [
                DropdownMenuItem(value: 'document_review', child: Text('Cotejo documental')),
                DropdownMenuItem(value: 'identity_rectification', child: Text('Rectificación de identidad')),
              ],
            ],
            onChanged: _saving ? null : (value) => setState(() { _reason = value!; _confirmed = false; }),
          ),
          CheckboxListTile(contentPadding: EdgeInsets.zero, value: _confirmed,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Confirmo el cotejo presencial del documento y los datos de esta persona.'),
            subtitle: const Text('Se registrarán los campos modificados, no sus valores, y el responsable.'),
            onChanged: _saving ? null : (value) => setState(() => _confirmed = value == true)),
          if (_error != null) Semantics(liveRegion: true, child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          if (history.isNotEmpty) ...[
            const Divider(), Text('Últimos cotejos en este laboratorio', style: Theme.of(context).textTheme.titleSmall),
            for (final row in history) ListTile(dense: true, contentPadding: EdgeInsets.zero,
              title: Text(switch (row['reason']) {
                'initial_admission' => 'Admisión inicial',
                'identity_rectification' => 'Rectificación de identidad',
                _ => 'Cotejo documental',
              }),
              subtitle: Text('${row['actorEmail'] ?? ''} · ${row['createdAt'] ?? ''}\nCampos: ${(row['changedFields'] as List? ?? []).map((key) => _labels[key] ?? (key == 'rutVerification' ? 'Verificación del RUT' : key)).join(', ')}'),
            ),
          ],
        ],
      ))),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: _saving || _referralMismatch || !_confirmed ? null : _save,
          child: Text(_saving ? 'Guardando…' : 'Guardar y verificar')),
      ],
    ));
  }
}


class _PreadmissionDialog extends StatefulWidget {
  const _PreadmissionDialog({required this.api,required this.lab,required this.onExpired});
  final AuthApi api;
  final String lab;
  final VoidCallback onExpired;
  @override
  State<_PreadmissionDialog> createState() => _PreadmissionDialogState();
}

class _PreadmissionDialogState extends State<_PreadmissionDialog> {
  final _form = GlobalKey<FormState>();
  static const _labels = {
    'email':'Correo electrónico','firstName':'Primer nombre','additionalNames':'Otros nombres',
    'firstSurname':'Primer apellido','secondSurname':'Segundo apellido',
    'birthDate':'Fecha de nacimiento (AAAA-MM-DD)','rut':'RUT (si corresponde)','phone':'Teléfono',
  };
  final _fields = {for (final key in _labels.keys) key: TextEditingController()};
  bool _busy = true, _confirmed = false;
  String? _message, _editingId, _editingRevision;
  List<Map> _pending = [];
  String get _path => '/labs/${widget.lab}/preadmissions';
  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() {
    for (final controller in _fields.values) { controller.dispose(); }
    super.dispose();
  }
  Future<void> _refresh() async {
    final result = await widget.api.silMainRequest(_path);
    if (mounted) setState(() => _pending = (result['admissions'] as List).whereType<Map>().toList());
  }
  Future<void> _load() async {
    try { await _refresh(); }
    on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  void _handle(AuthFailure error) {
    if (!mounted) return;
    if (error.status == 401) { Navigator.pop(context); widget.onExpired(); return; }
    setState(() => _message = error.status == 409
      ? 'Existe una ficha, cuenta o RUT asociado, o cambió el estado. Revisa las admisiones pendientes.'
      : error.message);
  }
  Future<void> _save() async {
    if (_busy || !_confirmed || !_form.currentState!.validate()) return;
    setState(() { _busy = true; _message = null; });
    try {
      final editing = _editingId != null;
      final result = await widget.api.silMainRequest(editing ? '$_path/$_editingId' : _path, body: {
        if (!editing) 'email':_fields['email']!.text.trim().toLowerCase(),
        if (editing) 'revision':_editingRevision,
        'identityConfirmed':true,
        'profile': {for (final entry in _fields.entries.where((e) => e.key != 'email'))
          entry.key:entry.value.text.trim().isEmpty ? null : entry.value.text.trim()},
      });
      if (!mounted) return;
      for (final controller in _fields.values) { controller.clear(); }
      setState(() {
        _confirmed = false;
        _editingId = null;
        _editingRevision = null;
        _message = editing ? 'Ficha pendiente rectificada y cotejo registrado.' : result['delivery'] == 'accepted'
          ? 'Ficha registrada. Gmail aceptó la invitación; el código se envió únicamente al paciente.'
          : 'Ficha pendiente, pero no se confirmó el envío. Cancela la admisión y vuelve a registrarla cuando el correo esté disponible.';
      });
      await _refresh();
    } on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  Future<void> _edit(Map row) async {
    if (_busy) return;
    setState(() { _busy = true; _message = null; });
    try {
      final result = await widget.api.silMainRequest('$_path/${row['id']}');
      if (!mounted) return;
      final data = result['admission'] as Map;
      for (final entry in _fields.entries) {
        entry.value.text = data[entry.key] as String? ?? '';
      }
      setState(() {
        _editingId = data['id'] as String;
        _editingRevision = data['revision'] as String;
        _confirmed = false;
        _message = 'Editando ficha pendiente. El correo de la invitación no puede modificarse.';
      });
    } on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  void _clearEdit() {
    for (final controller in _fields.values) { controller.clear(); }
    setState(() {
      _editingId = null; _editingRevision = null; _confirmed = false; _message = null;
    });
  }
  Future<void> _cancel(Map row) async {
    final confirm = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Cancelar admisión'),
      content: const Text('Se invalidará la invitación y se retirarán los datos personales pendientes.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('Volver')),
        FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('Cancelar admisión')),
      ],
    ));
    if (!mounted || confirm != true || _busy) return;
    setState(() { _busy = true; _message = null; });
    try {
      await widget.api.silMainRequest('$_path/${row['id']}/cancel',body:{});
      await _refresh();
      if (mounted) {
        if (_editingId == row['id']) _clearEdit();
        setState(() => _message = 'Admisión cancelada e invitación invalidada.');
      }
    } on AuthFailure catch (error) { _handle(error); }
    finally { if (mounted) setState(() => _busy = false); }
  }
  @override
  Widget build(BuildContext context) => PopScope(canPop: !_busy, child: AlertDialog(
    scrollable: true, title: const Text('Admisión previa a la activación'),
    content: SizedBox(width: 580,child: Form(key:_form,child:Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min,
      children:[
        const Text('Registra la ficha después de cotejar el documento original. El paciente recibirá el código exclusivamente por correo. No se necesita una orden médica.'),
        const SizedBox(height:12),
        for (final entry in _labels.entries) Padding(padding:const EdgeInsets.only(bottom:8),child:TextFormField(
          controller:_fields[entry.key],enabled:!_busy && !(_editingId != null && entry.key == 'email'),
          maxLength:entry.key=='email'?254:entry.key=='rut'?20:entry.key=='birthDate'?10:entry.key=='phone'?40:150,
          keyboardType:entry.key=='email'?TextInputType.emailAddress:null,
          decoration:InputDecoration(labelText:entry.value,counterText:''),
          onChanged:(_) => setState(() { _confirmed=false; }),
          validator:(value){
            final text=value?.trim()??'';
            if(const {'email','firstName','firstSurname','birthDate'}.contains(entry.key)&&text.isEmpty)return 'Completa este dato.';
            if(entry.key=='email'&&(!text.contains('@')||text.contains(' ')))return 'Revisa el correo.';
            if(entry.key=='birthDate'&&!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text))return 'Usa AAAA-MM-DD.';
            return null;
          },
        )),
        CheckboxListTile(value:_confirmed,contentPadding:EdgeInsets.zero,
          title:const Text('Confirmo el cotejo presencial de identidad y el correo indicado por el paciente.'),
          onChanged:_busy?null:(value)=>setState(()=>_confirmed=value==true)),
        FilledButton(onPressed:_busy||!_confirmed?null:_save,
          child:Text(_editingId == null ? 'Registrar ficha y enviar invitación' : 'Guardar rectificación')),
        if (_editingId != null)
          TextButton(onPressed:_busy?null:_clearEdit,child:const Text('Salir de la edición')),
        if(_busy)const LinearProgressIndicator(),
        if(_message!=null)Semantics(liveRegion:true,child:Text(_message!)),
        const Divider(height:28),
        Text('Admisiones pendientes',style:Theme.of(context).textTheme.titleMedium),
        if(_pending.isEmpty)const Text('No hay admisiones pendientes.'),
        for(final row in _pending) ListTile(contentPadding:EdgeInsets.zero,
          title:Text('${row['name']??''}'),
          subtitle:Text('${row['email']??''}\nVence: ${row['expiresAt']??''}'),
          trailing:Wrap(spacing:4,children:[
            IconButton(tooltip:'Editar ficha pendiente',onPressed:_busy?null:()=>_edit(row),icon:const Icon(Icons.edit_outlined)),
            TextButton(onPressed:_busy?null:()=>_cancel(row),child:const Text('Cancelar')),
          ])),
      ],
    ))),
    actions:[TextButton(onPressed:_busy?null:()=>Navigator.pop(context),child:const Text('Cerrar'))],
  ));
}
