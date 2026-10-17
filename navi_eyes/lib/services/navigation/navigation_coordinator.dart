import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../models/location_observation.dart';
import '../../models/navigation_destination.dart';
import '../../models/navigation_features.dart';
import '../../models/navigation_observation.dart';
import '../../models/navigation_route.dart';
import '../location/location_service.dart';
import 'navigation_math.dart';
import 'routing_service.dart';

const defaultMaximumNavigationAccuracy = 40.0;
const defaultRouteDeviationThreshold = 30.0;
const defaultRouteRecalculationInterval = Duration(seconds: 60);

class NavigationCoordinator extends ChangeNotifier {
  NavigationCoordinator({
    LocationService? locationService,
    RoutingService? routingService,
    this.maximumAccuracyMeters = defaultMaximumNavigationAccuracy,
    this.deviationThresholdMeters = defaultRouteDeviationThreshold,
    this.recalculationInterval = defaultRouteRecalculationInterval,
    DateTime Function()? now,
  }) : _locationService = locationService ?? LocationService(),
       _routingService = routingService ?? createDefaultRoutingService(),
       _now = now ?? DateTime.now {
    if (!maximumAccuracyMeters.isFinite ||
        maximumAccuracyMeters <= 0 ||
        !deviationThresholdMeters.isFinite ||
        deviationThresholdMeters <= 0 ||
        recalculationInterval.isNegative) {
      throw ArgumentError('Los umbrales de navegación deben ser positivos.');
    }
    _observation = _baseObservation(NavigationServiceState.idle);
  }

  final LocationService _locationService;
  final RoutingService _routingService;
  final double maximumAccuracyMeters;
  final double deviationThresholdMeters;
  final Duration recalculationInterval;
  final DateTime Function() _now;

  late NavigationObservation _observation;
  LocationObservation? _location;
  NavigationDestination? _destination;
  NavigationRoute? _route;
  StreamSubscription<LocationObservation>? _subscription;
  DateTime? _lastRouteAttempt;
  int _nextStepIndex = 0;
  bool _recalculating = false;
  bool _disposed = false;
  bool _requestingRoute = false;
  int _destinationVersion = 0;

  NavigationObservation get observation => _observation;
  LocationObservation? get location => _location;
  LocationAccessStatus? get locationAccessStatus =>
      _locationService.lastAccessStatus;
  NavigationDestination? get destination => _destination;
  NavigationRoute? get route => _route;
  bool get isNavigating => _subscription != null;
  bool get isRouteRequestInProgress => _requestingRoute || _recalculating;
  bool get routingProviderConfigured => _routingService.isConfigured;
  bool get proxyRoutingConfigured =>
      _routingService is ProxyRoutingService && _routingService.isConfigured;
  bool get usesSimulatedRoutes => _routingService is FakeRoutingService;
  String get routingProviderDescription => switch (_routingService) {
    FakeRoutingService() =>
      'FakeRoutingService activa. Proxy de rutas reales: NOT CONFIGURED.',
    ProxyRoutingService() when _routingService.isConfigured =>
      'Proxy de rutas peatonales configurado.',
    ProxyRoutingService() => 'Proxy de rutas reales: NOT CONFIGURED.',
    _ => 'Proveedor de rutas personalizado.',
  };

  NavigationFeatures get features => NavigationFeatures.fromObservations(
    navigation: _observation,
    location: _location,
    now: _now(),
  );

  Future<void> refreshLocation() async {
    _setState(NavigationServiceState.locating, 'Consultando ubicación…');
    try {
      final value = await _locationService.currentLocation();
      _location = value;
      if (!_isUsable(value)) {
        _setState(
          NavigationServiceState.locationUnavailable,
          value.isStale
              ? 'La ubicación disponible es antigua.'
              : 'La precisión GPS todavía es insuficiente.',
        );
        return;
      }
      _setState(NavigationServiceState.ready, 'Ubicación actual disponible.');
    } on LocationServiceException catch (error) {
      _setLocationFailure(error);
    } catch (error) {
      _setState(NavigationServiceState.error, 'Falló la ubicación: $error');
    }
  }

  void setDestination(NavigationDestination destination) {
    _destinationVersion++;
    _destination = destination;
    _route = null;
    _nextStepIndex = 0;
    _setState(
      _location == null
          ? NavigationServiceState.idle
          : NavigationServiceState.ready,
      'Destino configurado: ${destination.name}.',
    );
  }

  Future<void> requestRoute() async {
    if (_requestingRoute || _recalculating || _disposed) return;
    final destination = _destination;
    if (destination == null) {
      _setState(NavigationServiceState.routeUnavailable, 'Falta el destino.');
      return;
    }
    if (!_routingService.isConfigured) {
      _setState(
        NavigationServiceState.routeUnavailable,
        'El proveedor de rutas no está configurado.',
      );
      return;
    }
    _requestingRoute = true;
    final version = _destinationVersion;
    try {
      if (_location == null || !_isUsable(_location!)) {
        await refreshLocation();
      }
      if (_disposed || version != _destinationVersion) return;
      final location = _location;
      if (location == null || !_isUsable(location)) return;
      _setState(NavigationServiceState.routing, 'Solicitando ruta peatonal…');
      try {
        _lastRouteAttempt = _now();
        final route = await _routingService.walkingRoute(
          origin: GeoPoint(location.latitude!, location.longitude!),
          destination: destination,
        );
        if (_disposed || version != _destinationVersion) return;
        _route = route;
        _nextStepIndex = 0;
        _updateNavigation(location, state: NavigationServiceState.routeReady);
      } catch (error) {
        if (_disposed || version != _destinationVersion) return;
        _setState(
          NavigationServiceState.routeUnavailable,
          'No fue posible obtener la ruta: $error',
        );
      }
    } finally {
      _requestingRoute = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> startNavigation() async {
    if (_route == null) await requestRoute();
    if (_route == null || _subscription != null || _disposed) return;
    final location = _location;
    if (location == null || !_isUsable(location)) return;
    _updateNavigation(location, state: NavigationServiceState.navigating);
    try {
      _subscription = _locationService.watchLocations().listen(
        _onLocation,
        onError: (Object error) {
          if (error is LocationServiceException) {
            _setLocationFailure(error);
          } else {
            _setState(
              NavigationServiceState.locationUnavailable,
              'Se interrumpieron las actualizaciones GPS: $error',
            );
          }
        },
        onDone: () {
          if (_subscription == null || _disposed) return;
          _subscription = null;
          _setState(
            NavigationServiceState.locationUnavailable,
            'El proveedor dejó de enviar actualizaciones GPS.',
          );
        },
      );
    } catch (error) {
      _setState(
        NavigationServiceState.locationUnavailable,
        'No fue posible iniciar seguimiento GPS: $error',
      );
    }
  }

  Future<void> stopNavigation() async {
    final subscription = _subscription;
    _subscription = null;
    _setState(NavigationServiceState.stopped, 'Navegación detenida.');
    await subscription?.cancel();
  }

  void _onLocation(LocationObservation value) {
    if (_disposed || _subscription == null) return;
    _location = value.withStaleness(
      now: _now(),
      maximumAge: _locationService.maximumAge,
    );
    if (!_isUsable(_location!)) {
      _setState(
        NavigationServiceState.locationUnavailable,
        _location!.isStale
            ? 'Actualización GPS antigua; no se generan instrucciones.'
            : 'Precisión GPS insuficiente; no se generan instrucciones.',
      );
      return;
    }
    _updateNavigation(_location!, state: NavigationServiceState.navigating);
  }

  void _updateNavigation(
    LocationObservation location, {
    required NavigationServiceState state,
  }) {
    final route = _route;
    if (route == null) {
      _setState(state, 'Ubicación actualizada.');
      return;
    }
    final point = GeoPoint(location.latitude!, location.longitude!);
    if (!route.hasValidGeometry) {
      _observation = NavigationObservation(
        gpsAvailable: true,
        gpsAccuracyMeters: location.accuracyMeters,
        destinationConfigured: true,
        routeAvailable: true,
        distanceRemainingMeters: route.distanceMeters,
        durationRemaining: route.duration,
        nextManeuver: route.steps.first.instruction,
        relativeDirection: RelativeDirection.unknown,
        routeDeviationMeters: null,
        timestamp: _now(),
        state: state,
        message:
            'Ruta sin geometría válida: se conservan los totales e '
            'instrucciones; el progreso y la desviación no están disponibles.',
      );
      notifyListeners();
      return;
    }
    final projection = projectOnRoute(point, route.geometry);
    while (_nextStepIndex < route.steps.length - 1 &&
        geographicDistanceMeters(point, route.steps[_nextStepIndex].end) <=
            12) {
      _nextStepIndex++;
    }
    final step = route.steps[_nextStepIndex];
    final progress = projection.routeLengthMeters <= 0
        ? 0.0
        : (projection.distanceAlongMeters / projection.routeLengthMeters).clamp(
            0.0,
            1.0,
          );
    final remaining = route.distanceMeters * (1 - progress);
    final remainingDuration = Duration(
      milliseconds: (route.duration.inMilliseconds * (1 - progress)).round(),
    );
    final targetBearing = bearingDegrees(point, step.end);
    _observation = NavigationObservation(
      gpsAvailable: true,
      gpsAccuracyMeters: location.accuracyMeters,
      destinationConfigured: true,
      routeAvailable: true,
      distanceRemainingMeters: remaining,
      durationRemaining: remainingDuration,
      nextManeuver: step.instruction,
      nextManeuverDistanceMeters: geographicDistanceMeters(point, step.end),
      relativeDirection: relativeDirection(
        headingDegrees: location.headingDegrees,
        targetBearingDegrees: targetBearing,
      ),
      routeDeviationMeters: projection.deviationMeters,
      timestamp: _now(),
      state: state,
      message: projection.deviationMeters > deviationThresholdMeters
          ? 'Posible desviación de la ruta.'
          : usesSimulatedRoutes
          ? 'Ruta peatonal simulada disponible.'
          : 'Ruta peatonal del proveedor configurado disponible.',
    );
    notifyListeners();
    if (state == NavigationServiceState.navigating &&
        projection.deviationMeters > deviationThresholdMeters) {
      unawaited(_maybeRecalculate());
    }
  }

  Future<void> _maybeRecalculate() async {
    if (_recalculating || _requestingRoute || !_routingService.isConfigured) {
      return;
    }
    final last = _lastRouteAttempt;
    if (last != null && _now().difference(last) < recalculationInterval) return;
    final location = _location;
    final destination = _destination;
    if (location == null || destination == null || !_isUsable(location)) return;
    _recalculating = true;
    final version = _destinationVersion;
    try {
      _lastRouteAttempt = _now();
      final route = await _routingService.walkingRoute(
        origin: GeoPoint(location.latitude!, location.longitude!),
        destination: destination,
      );
      if (_disposed || version != _destinationVersion) return;
      _route = route;
      _nextStepIndex = 0;
      _updateNavigation(location, state: NavigationServiceState.navigating);
    } catch (error) {
      if (_disposed || version != _destinationVersion) return;
      _observation = NavigationObservation(
        gpsAvailable: true,
        gpsAccuracyMeters: location.accuracyMeters,
        destinationConfigured: true,
        routeAvailable: true,
        distanceRemainingMeters: _observation.distanceRemainingMeters,
        durationRemaining: _observation.durationRemaining,
        nextManeuver: _observation.nextManeuver,
        nextManeuverDistanceMeters: _observation.nextManeuverDistanceMeters,
        relativeDirection: _observation.relativeDirection,
        routeDeviationMeters: _observation.routeDeviationMeters,
        timestamp: _now(),
        state: NavigationServiceState.navigating,
        message: 'No fue posible recalcular la ruta: $error',
      );
      notifyListeners();
    } finally {
      _recalculating = false;
      if (!_disposed) notifyListeners();
    }
  }

  bool _isUsable(LocationObservation value) =>
      value.available &&
      !value.isStale &&
      value.accuracyMeters != null &&
      value.accuracyMeters! <= maximumAccuracyMeters;

  void _setLocationFailure(LocationServiceException error) {
    final state = switch (error.status) {
      LocationAccessStatus.servicesDisabled =>
        NavigationServiceState.locationServicesDisabled,
      LocationAccessStatus.permissionDenied ||
      LocationAccessStatus.permissionDeniedForever =>
        NavigationServiceState.permissionDenied,
      LocationAccessStatus.ready || LocationAccessStatus.providerError =>
        NavigationServiceState.locationUnavailable,
    };
    _setState(state, error.message);
  }

  void _setState(NavigationServiceState state, String message) {
    if (_disposed) return;
    _observation = NavigationObservation(
      gpsAvailable: _location?.available == true && _location?.isStale == false,
      gpsAccuracyMeters: _location?.accuracyMeters,
      destinationConfigured: _destination != null,
      routeAvailable: _route != null,
      distanceRemainingMeters: null,
      durationRemaining: null,
      nextManeuver: null,
      relativeDirection: RelativeDirection.unknown,
      routeDeviationMeters: null,
      timestamp: _now(),
      state: state,
      message: message,
    );
    notifyListeners();
  }

  NavigationObservation _baseObservation(NavigationServiceState state) =>
      NavigationObservation(
        gpsAvailable: false,
        gpsAccuracyMeters: null,
        destinationConfigured: false,
        routeAvailable: false,
        distanceRemainingMeters: null,
        durationRemaining: null,
        nextManeuver: null,
        relativeDirection: RelativeDirection.unknown,
        routeDeviationMeters: null,
        timestamp: _now(),
        state: state,
      );

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    _subscription = null;
    super.dispose();
  }
}
